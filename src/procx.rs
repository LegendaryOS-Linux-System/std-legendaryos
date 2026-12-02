use crate::util::*;
use mlua::prelude::*;
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

fn pipe() -> io::Result<(OwnedFd, OwnedFd)> {
    let mut fds = [0i32; 2];
    if unsafe { libc::pipe2(fds.as_mut_ptr(), libc::O_CLOEXEC) } != 0 {
        return Err(io::Error::last_os_error());
    }
    unsafe { Ok((OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1]))) }
}

fn dup_std(fd: i32) -> io::Result<OwnedFd> {
    let n = unsafe { libc::fcntl(fd, libc::F_DUPFD_CLOEXEC, 3) };
    if n < 0 {
        return Err(io::Error::last_os_error());
    }
    unsafe { Ok(OwnedFd::from_raw_fd(n)) }
}

fn block_sigpipe() -> libc::sigset_t {
    unsafe {
        let mut set: libc::sigset_t = std::mem::zeroed();
        let mut old: libc::sigset_t = std::mem::zeroed();
        libc::sigemptyset(&mut set);
        libc::sigaddset(&mut set, libc::SIGPIPE);
        libc::pthread_sigmask(libc::SIG_BLOCK, &set, &mut old);
        old
    }
}

/// Zapis, który nie zabije skryptu przez SIGPIPE (zamiast tego zwraca EPIPE).
fn write_nosigpipe<W: Write>(w: &mut W, data: &[u8]) -> io::Result<()> {
    unsafe {
        let mut was_pending: libc::sigset_t = std::mem::zeroed();
        libc::sigpending(&mut was_pending);
        let had = libc::sigismember(&was_pending, libc::SIGPIPE) == 1;
        let old = block_sigpipe();
        let r = w.write_all(data).and_then(|_| w.flush());
        if !had {
            // skonsumuj SIGPIPE wygenerowany przez nasz zapis
            let mut set: libc::sigset_t = std::mem::zeroed();
            libc::sigemptyset(&mut set);
            libc::sigaddset(&mut set, libc::SIGPIPE);
            let ts = libc::timespec {
                tv_sec: 0,
                tv_nsec: 0,
            };
            libc::sigtimedwait(&set, std::ptr::null_mut(), &ts);
        }
        libc::pthread_sigmask(libc::SIG_SETMASK, &old, std::ptr::null_mut());
        r
    }
}

pub(crate) fn build(spec: &LuaTable) -> LuaResult<(Command, String)> {
    let argv: LuaTable = spec.get("argv")?;
    let n = argv.raw_len();
    if n == 0 {
        return Err(LuaError::runtime("pusta lista argv"));
    }
    let first: LuaString = argv.get(1)?;
    let name = String::from_utf8_lossy(&first.as_bytes()).into_owned();
    let mut c = Command::new(os(&first));
    for i in 2..=n {
        let a: LuaString = argv.get(i)?;
        c.arg(os(&a));
    }
    if spec.get::<bool>("env_clear").unwrap_or(false) {
        c.env_clear();
    }
    if let Some(env) = spec.get::<Option<LuaTable>>("env")? {
        for pair in env.pairs::<LuaString, LuaValue>() {
            let (k, v) = pair?;
            match v {
                LuaValue::String(s) => {
                    c.env(os(&k), os(&s));
                }
                LuaValue::Nil | LuaValue::Boolean(false) => {
                    c.env_remove(os(&k));
                }
                _ => {
                    return Err(LuaError::runtime(
                        "wartość env musi być stringiem lub false",
                    ))
                }
            }
        }
    }
    if let Some(cwd) = spec.get::<Option<LuaString>>("cwd")? {
        c.current_dir(path(&cwd));
    }
    if spec.get::<Option<bool>>("setsid")?.unwrap_or(false) {
        // nowa sesja = nowa grupa procesów (lider: dziecko) i brak terminala sterującego
        unsafe {
            c.pre_exec(|| {
                if libc::setsid() < 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
    }
    Ok((c, name))
}

fn mode_stdio(mode: &str) -> Stdio {
    match mode {
        "null" => Stdio::null(),
        "pipe" => Stdio::piped(),
        _ => Stdio::inherit(),
    }
}

fn status_pair(s: &ExitStatus) -> (Option<i32>, Option<i32>) {
    (s.code(), s.signal())
}

fn drain(fd: OwnedFd) -> JoinHandle<Vec<u8>> {
    thread::spawn(move || {
        let mut f = File::from(fd);
        let mut v = Vec::new();
        let _ = f.read_to_end(&mut v);
        v
    })
}

fn kill_all(children: &mut Vec<Child>, pgid: Option<i32>) {
    if let Some(pg) = pgid {
        unsafe { libc::kill(-pg, libc::SIGKILL) };
    }
    for c in children.iter_mut() {
        let _ = c.kill();
        let _ = c.wait();
    }
}

/// Wysyła sygnał do całej grupy (jeśli jest) albo do wciąż żyjących etapów.
fn signal_stages(pids: &[i32], done: &[Option<ExitStatus>], pgid: Option<i32>, sig: i32) {
    match pgid {
        Some(pg) => unsafe {
            libc::kill(-pg, sig);
        },
        None => {
            for (i, pid) in pids.iter().enumerate() {
                if done[i].is_none() {
                    unsafe { libc::kill(*pid, sig) };
                }
            }
        }
    }
}

fn opt_str(t: &LuaTable, k: &str, default: &str) -> LuaResult<String> {
    Ok(t.get::<Option<String>>(k)?
        .unwrap_or_else(|| default.to_string()))
}

/// exec(specs, opts): blokujące wykonanie pipeline'u (1..n etapów) z przechwytywaniem.
/// opts: stdin = "inherit"|"null", input = string, stdout = "inherit"|"null"|"pipe",
///       stderr = "inherit"|"null"|"pipe"|"stdout"
fn exec(lua: &Lua, (specs, opts): (LuaTable, Option<LuaTable>)) -> Ret {
    let opts = match opts {
        Some(o) => o,
        None => lua.create_table()?,
    };
    let stdin_mode = opt_str(&opts, "stdin", "inherit")?;
    let stdout_mode = opt_str(&opts, "stdout", "inherit")?;
    let stderr_mode = opt_str(&opts, "stderr", "inherit")?;
    let input: Option<LuaString> = opts.get("input")?;
    let timeout: Option<f64> = opts.get("timeout")?;
    let grace: f64 = opts.get::<Option<f64>>("kill_after")?.unwrap_or(2.0);
    let tsig: i32 = opts
        .get::<Option<i32>>("timeout_signal")?
        .unwrap_or(libc::SIGTERM);
    // przy timeout domyślnie własna grupa procesów, żeby zabić też potomków
    let want_group = opts
        .get::<Option<bool>>("pgroup")?
        .unwrap_or(timeout.is_some());
    let n = specs.raw_len();
    if n == 0 {
        return fail_msg("pusty pipeline");
    }

    macro_rules! tryio {
        ($e:expr) => {
            match $e {
                Ok(v) => v,
                Err(e) => return fail(e),
            }
        };
    }

    // pipe wyjścia końcowego i błędów
    let mut out_r: Option<OwnedFd> = None;
    let mut out_w: Option<OwnedFd> = None;
    if stdout_mode == "pipe" {
        let (r, w) = tryio!(pipe());
        out_r = Some(r);
        out_w = Some(w);
    }
    let mut err_r: Option<OwnedFd> = None;
    let mut err_w: Option<OwnedFd> = None;
    if stderr_mode == "pipe" {
        let (r, w) = tryio!(pipe());
        err_r = Some(r);
        err_w = Some(w);
    }

    // stdin dla pierwszego etapu
    let mut first_stdin: Option<Stdio> = None;
    let mut in_writer: Option<OwnedFd> = None;
    if input.is_some() {
        let (r, w) = tryio!(pipe());
        first_stdin = Some(Stdio::from(r));
        in_writer = Some(w);
    }
    let first_stdin = first_stdin.unwrap_or_else(|| mode_stdio(&stdin_mode));
    let mut first_stdin = Some(first_stdin);

    let mut children: Vec<Child> = Vec::new();
    let mut prev_read: Option<OwnedFd> = None;
    let mut pgid: Option<i32> = None;

    for i in 1..=n {
        let spec: LuaTable = specs.get(i)?;
        let (mut cmd, name) = build(&spec)?;
        if want_group && !spec.get::<Option<bool>>("setsid")?.unwrap_or(false) {
            cmd.process_group(pgid.unwrap_or(0));
        }
        // stdin
        if i == 1 {
            cmd.stdin(first_stdin.take().unwrap());
        } else {
            cmd.stdin(Stdio::from(prev_read.take().unwrap()));
        }
        // stdout
        if i < n {
            let (r, w) = tryio!(pipe());
            prev_read = Some(r);
            cmd.stdout(Stdio::from(w));
        } else {
            match stdout_mode.as_str() {
                "pipe" => {
                    cmd.stdout(Stdio::from(tryio!(out_w.as_ref().unwrap().try_clone())));
                }
                "null" => {
                    cmd.stdout(Stdio::null());
                }
                _ => {
                    cmd.stdout(Stdio::inherit());
                }
            }
        }
        // stderr
        match stderr_mode.as_str() {
            "pipe" => {
                cmd.stderr(Stdio::from(tryio!(err_w.as_ref().unwrap().try_clone())));
            }
            "null" => {
                cmd.stderr(Stdio::null());
            }
            "stdout" => {
                if let Some(w) = out_w.as_ref() {
                    cmd.stderr(Stdio::from(tryio!(w.try_clone())));
                } else if stdout_mode == "null" {
                    cmd.stderr(Stdio::null());
                } else {
                    cmd.stderr(Stdio::from(tryio!(dup_std(1))));
                }
            }
            _ => {
                cmd.stderr(Stdio::inherit());
            }
        }
        match cmd.spawn() {
            Ok(c) => {
                if want_group && pgid.is_none() {
                    pgid = Some(c.id() as i32);
                }
                children.push(c)
            }
            Err(e) => {
                kill_all(&mut children, pgid);
                let (_, msg, code) = fail(e)?;
                return Ok((
                    LuaValue::Nil,
                    Some(format!("{}: {}", name, msg.unwrap_or_default())),
                    code,
                ));
            }
        }
        drop(cmd); // zamyka kopie końców zapisu w rodzicu
    }
    drop(out_w);
    drop(err_w);

    let out_h = out_r.map(drain);
    let err_h = err_r.map(drain);
    let in_h = match (in_writer, input) {
        (Some(w), Some(data)) => {
            let bytes = data.as_bytes().to_vec();
            Some(thread::spawn(move || {
                let mut f = File::from(w);
                let _ = write_nosigpipe(&mut f, &bytes);
            }))
        }
        _ => None,
    };

    let pids: Vec<i32> = children.iter().map(|c| c.id() as i32).collect();
    let mut statuses: Vec<Option<ExitStatus>> = vec![None; children.len()];
    let mut timed_out = false;
    match timeout {
        None => {
            for (i, c) in children.iter_mut().enumerate() {
                statuses[i] = Some(tryio!(c.wait()));
            }
        }
        Some(t) => {
            let deadline = Instant::now() + Duration::from_secs_f64(t.max(0.0));
            let mut term_at: Option<Instant> = None;
            let mut killed = false;
            let mut step = Duration::from_millis(1);
            loop {
                let mut pending = false;
                for (i, c) in children.iter_mut().enumerate() {
                    if statuses[i].is_none() {
                        match c.try_wait() {
                            Ok(Some(st)) => statuses[i] = Some(st),
                            Ok(None) => pending = true,
                            Err(e) => return fail(e),
                        }
                    }
                }
                if !pending {
                    break;
                }
                let now = Instant::now();
                if term_at.is_none() && now >= deadline {
                    signal_stages(&pids, &statuses, pgid, tsig);
                    timed_out = true;
                    term_at = Some(now);
                }
                if let Some(ts) = term_at {
                    if !killed && now.duration_since(ts).as_secs_f64() >= grace {
                        signal_stages(&pids, &statuses, pgid, libc::SIGKILL);
                        killed = true;
                    }
                }
                thread::sleep(step);
                step = (step * 2).min(Duration::from_millis(20));
            }
            if timed_out {
                // posprzątaj ewentualnych potomków, którzy przeżyli lidera
                if let Some(pg) = pgid {
                    unsafe { libc::kill(-pg, libc::SIGKILL) };
                }
            }
        }
    }
    let stages = lua.create_table()?;
    for (i, st) in statuses.iter().enumerate() {
        let (code, sig) = status_pair(&st.unwrap());
        let e = lua.create_table()?;
        e.set("pid", pids[i])?;
        e.set("code", code)?;
        e.set("signal", sig)?;
        stages.push(e)?;
    }
    if let Some(h) = in_h {
        let _ = h.join();
    }
    let res = lua.create_table()?;
    res.set("stages", stages)?;
    res.set("timed_out", timed_out)?;
    if let Some(h) = out_h {
        res.set("out", lua.create_string(h.join().unwrap_or_default())?)?;
    }
    if let Some(h) = err_h {
        res.set("err", lua.create_string(h.join().unwrap_or_default())?)?;
    }
    ok(lua, res)
}

/// Uchwyt do procesu działającego w tle.
pub(crate) struct Handle {
    child: Child,
    grouped: bool,
}

impl Handle {
    /// Deskryptor strumienia do poll(): "out" (stdout) albo "err" (stderr).
    pub(crate) fn stream_fd(&self, which: &str) -> Option<RawFd> {
        match which {
            "err" | "stderr" => self.child.stderr.as_ref().map(|s| s.as_raw_fd()),
            _ => self.child.stdout.as_ref().map(|s| s.as_raw_fd()),
        }
    }
}

fn pair(lua: &Lua, st: ExitStatus) -> LuaResult<LuaMultiValue> {
    let (c, s) = status_pair(&st);
    (c, s).into_lua_multi(lua)
}

impl LuaUserData for Handle {
    fn add_methods<M: LuaUserDataMethods<Self>>(m: &mut M) {
        m.add_method("pid", |_, this, ()| Ok(this.child.id()));
        m.add_method_mut("wait", |lua, this, ()| {
            this.child.stdin.take(); // domknij stdin, żeby proces mógł skończyć
            match this.child.wait() {
                Ok(st) => pair(lua, st),
                Err(e) => Err(LuaError::runtime(clean_msg(&e))),
            }
        });
        // false = jeszcze działa; w przeciwnym razie (code, signal)
        m.add_method_mut("try_wait", |lua, this, ()| match this.child.try_wait() {
            Ok(Some(st)) => pair(lua, st),
            Ok(None) => false.into_lua_multi(lua),
            Err(e) => Err(LuaError::runtime(clean_msg(&e))),
        });
        m.add_method("kill", |lua, this, sig: Option<i32>| {
            let r = unsafe { libc::kill(this.child.id() as i32, sig.unwrap_or(libc::SIGTERM)) };
            if r == 0 {
                ok(lua, true)
            } else {
                fail(io::Error::last_os_error())
            }
        });
        // Czeka co najwyżej `secs` sekund: false = nadal działa, w przeciwnym razie (code, signal).
        m.add_method_mut("wait_timeout", |lua, this, secs: f64| {
            let deadline = Instant::now() + Duration::from_secs_f64(secs.max(0.0));
            let mut step = Duration::from_millis(1);
            loop {
                match this.child.try_wait() {
                    Ok(Some(st)) => return pair(lua, st),
                    Ok(None) => {}
                    Err(e) => return Err(LuaError::runtime(clean_msg(&e))),
                }
                if Instant::now() >= deadline {
                    return false.into_lua_multi(lua);
                }
                thread::sleep(step);
                step = (step * 2).min(Duration::from_millis(20));
            }
        });
        // Sygnał do całej grupy procesów (wymaga pgroup = true albo setsid = true przy spawn).
        m.add_method("kill_group", |lua, this, sig: Option<i32>| {
            if !this.grouped {
                return fail_msg(
                    "proces nie jest liderem grupy (użyj pgroup = true lub setsid = true)",
                );
            }
            let r = unsafe { libc::kill(-(this.child.id() as i32), sig.unwrap_or(libc::SIGTERM)) };
            if r == 0 {
                ok(lua, true)
            } else {
                fail(io::Error::last_os_error())
            }
        });
        m.add_method_mut("close_out", |_, this, ()| {
            this.child.stdout.take();
            Ok(true)
        });
        m.add_method_mut("close_err", |_, this, ()| {
            this.child.stderr.take();
            Ok(true)
        });
        // read_err(n): do n bajtów ze stderr; nil = EOF
        m.add_method_mut("read_err", |lua, this, n: Option<usize>| {
            match this.child.stderr.as_mut() {
                Some(r) => {
                    let mut buf = vec![0u8; n.unwrap_or(4096).max(1)];
                    match r.read(&mut buf) {
                        Ok(0) => ok(lua, LuaValue::Nil),
                        Ok(k) => ok(lua, lua.create_string(&buf[..k])?),
                        Err(e) => fail(e),
                    }
                }
                None => fail_msg("stderr nie jest potokiem"),
            }
        });
        m.add_method_mut("write", |lua, this, data: LuaString| {
            match this.child.stdin.as_mut() {
                Some(w) => match write_nosigpipe(w, &data.as_bytes()) {
                    Ok(_) => ok(lua, true),
                    Err(e) => fail(e),
                },
                None => fail_msg("stdin nie jest potokiem lub jest zamknięty"),
            }
        });
        m.add_method_mut("close_stdin", |_, this, ()| {
            this.child.stdin.take();
            Ok(true)
        });
        // read(n): do n bajtów ze stdout; nil = EOF
        m.add_method_mut("read", |lua, this, n: Option<usize>| {
            match this.child.stdout.as_mut() {
                Some(r) => {
                    let mut buf = vec![0u8; n.unwrap_or(4096).max(1)];
                    match r.read(&mut buf) {
                        Ok(0) => ok(lua, LuaValue::Nil),
                        Ok(k) => ok(lua, lua.create_string(&buf[..k])?),
                        Err(e) => fail(e),
                    }
                }
                None => fail_msg("stdout nie jest potokiem"),
            }
        });
        m.add_method_mut("read_all", |lua, this, ()| {
            match this.child.stdout.as_mut() {
                Some(r) => {
                    let mut v = Vec::new();
                    match r.read_to_end(&mut v) {
                        Ok(_) => ok(lua, lua.create_string(&v)?),
                        Err(e) => fail(e),
                    }
                }
                None => fail_msg("stdout nie jest potokiem"),
            }
        });
        m.add_method_mut("read_err_all", |lua, this, ()| {
            match this.child.stderr.as_mut() {
                Some(r) => {
                    let mut v = Vec::new();
                    match r.read_to_end(&mut v) {
                        Ok(_) => ok(lua, lua.create_string(&v)?),
                        Err(e) => fail(e),
                    }
                }
                None => fail_msg("stderr nie jest potokiem"),
            }
        });
    }
}

/// spawn(spec, {stdin,stdout,stderr = "inherit"|"null"|"pipe"}) -> uchwyt
fn spawn(lua: &Lua, (spec, opts): (LuaTable, Option<LuaTable>)) -> Ret {
    let opts = match opts {
        Some(o) => o,
        None => lua.create_table()?,
    };
    let (mut cmd, name) = build(&spec)?;
    let setsid = spec.get::<Option<bool>>("setsid")?.unwrap_or(false);
    let pgroup = opts.get::<Option<bool>>("pgroup")?.unwrap_or(false);
    if pgroup && !setsid {
        cmd.process_group(0);
    }
    cmd.stdin(mode_stdio(&opt_str(&opts, "stdin", "inherit")?));
    cmd.stdout(mode_stdio(&opt_str(&opts, "stdout", "inherit")?));
    cmd.stderr(mode_stdio(&opt_str(&opts, "stderr", "inherit")?));
    match cmd.spawn() {
        Ok(child) => ok(
            lua,
            Handle {
                child,
                grouped: pgroup || setsid,
            },
        ),
        Err(e) => {
            let (_, msg, code) = fail(e)?;
            Ok((
                LuaValue::Nil,
                Some(format!("{}: {}", name, msg.unwrap_or_default())),
                code,
            ))
        }
    }
}

/// exec_replace(spec): zastępuje bieżący proces (execvp). Wraca tylko przy błędzie.
fn exec_replace(_lua: &Lua, spec: LuaTable) -> Ret {
    let (mut cmd, name) = build(&spec)?;
    let e = cmd.exec();
    let (_, msg, code) = fail(e)?;
    Ok((
        LuaValue::Nil,
        Some(format!("{}: {}", name, msg.unwrap_or_default())),
        code,
    ))
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    t.set("exec", lua.create_function(exec)?)?;
    t.set("spawn", lua.create_function(spawn)?)?;
    t.set("exec_replace", lua.create_function(exec_replace)?)?;
    let _ = OsStrExt::as_bytes(std::ffi::OsStr::new(""));
    Ok(())
}
