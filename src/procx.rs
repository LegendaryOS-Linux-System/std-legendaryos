use crate::util::*;
use mlua::prelude::*;
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{FromRawFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread::{self, JoinHandle};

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
            let ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
            libc::sigtimedwait(&set, std::ptr::null_mut(), &ts);
        }
        libc::pthread_sigmask(libc::SIG_SETMASK, &old, std::ptr::null_mut());
        r
    }
}

fn build(spec: &LuaTable) -> LuaResult<(Command, String)> {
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
                _ => return Err(LuaError::runtime("wartość env musi być stringiem lub false")),
            }
        }
    }
    if let Some(cwd) = spec.get::<Option<LuaString>>("cwd")? {
        c.current_dir(path(&cwd));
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

fn kill_all(children: &mut Vec<Child>) {
    for c in children.iter_mut() {
        let _ = c.kill();
        let _ = c.wait();
    }
}

fn opt_str(t: &LuaTable, k: &str, default: &str) -> LuaResult<String> {
    Ok(t.get::<Option<String>>(k)?.unwrap_or_else(|| default.to_string()))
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

    for i in 1..=n {
        let spec: LuaTable = specs.get(i)?;
        let (mut cmd, name) = build(&spec)?;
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
            Ok(c) => children.push(c),
            Err(e) => {
                kill_all(&mut children);
                let (_, msg, code) = fail(e)?;
                return Ok((LuaValue::Nil, Some(format!("{}: {}", name, msg.unwrap_or_default())), code));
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

    let stages = lua.create_table()?;
    for c in children.iter_mut() {
        let pid = c.id();
        let st = tryio!(c.wait());
        let (code, sig) = status_pair(&st);
        let e = lua.create_table()?;
        e.set("pid", pid)?;
        e.set("code", code)?;
        e.set("signal", sig)?;
        stages.push(e)?;
    }
    if let Some(h) = in_h {
        let _ = h.join();
    }
    let res = lua.create_table()?;
    res.set("stages", stages)?;
    if let Some(h) = out_h {
        res.set("out", lua.create_string(h.join().unwrap_or_default())?)?;
    }
    if let Some(h) = err_h {
        res.set("err", lua.create_string(h.join().unwrap_or_default())?)?;
    }
    ok(lua, res)
}

/// Uchwyt do procesu działającego w tle.
struct Handle {
    child: Child,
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
            if r == 0 { ok(lua, true) } else { fail(io::Error::last_os_error()) }
        });
        m.add_method_mut("write", |lua, this, data: LuaString| match this.child.stdin.as_mut() {
            Some(w) => match write_nosigpipe(w, &data.as_bytes()) {
                Ok(_) => ok(lua, true),
                Err(e) => fail(e),
            },
            None => fail_msg("stdin nie jest potokiem lub jest zamknięty"),
        });
        m.add_method_mut("close_stdin", |_, this, ()| {
            this.child.stdin.take();
            Ok(true)
        });
        // read(n): do n bajtów ze stdout; nil = EOF
        m.add_method_mut("read", |lua, this, n: Option<usize>| match this.child.stdout.as_mut() {
            Some(r) => {
                let mut buf = vec![0u8; n.unwrap_or(4096).max(1)];
                match r.read(&mut buf) {
                    Ok(0) => ok(lua, LuaValue::Nil),
                    Ok(k) => ok(lua, lua.create_string(&buf[..k])?),
                    Err(e) => fail(e),
                }
            }
            None => fail_msg("stdout nie jest potokiem"),
        });
        m.add_method_mut("read_all", |lua, this, ()| match this.child.stdout.as_mut() {
            Some(r) => {
                let mut v = Vec::new();
                match r.read_to_end(&mut v) {
                    Ok(_) => ok(lua, lua.create_string(&v)?),
                    Err(e) => fail(e),
                }
            }
            None => fail_msg("stdout nie jest potokiem"),
        });
        m.add_method_mut("read_err_all", |lua, this, ()| match this.child.stderr.as_mut() {
            Some(r) => {
                let mut v = Vec::new();
                match r.read_to_end(&mut v) {
                    Ok(_) => ok(lua, lua.create_string(&v)?),
                    Err(e) => fail(e),
                }
            }
            None => fail_msg("stderr nie jest potokiem"),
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
    cmd.stdin(mode_stdio(&opt_str(&opts, "stdin", "inherit")?));
    cmd.stdout(mode_stdio(&opt_str(&opts, "stdout", "inherit")?));
    cmd.stderr(mode_stdio(&opt_str(&opts, "stderr", "inherit")?));
    match cmd.spawn() {
        Ok(child) => ok(lua, Handle { child }),
        Err(e) => {
            let (_, msg, code) = fail(e)?;
            Ok((LuaValue::Nil, Some(format!("{}: {}", name, msg.unwrap_or_default())), code))
        }
    }
}

/// exec_replace(spec): zastępuje bieżący proces (execvp). Wraca tylko przy błędzie.
fn exec_replace(_lua: &Lua, spec: LuaTable) -> Ret {
    let (mut cmd, name) = build(&spec)?;
    let e = cmd.exec();
    let (_, msg, code) = fail(e)?;
    Ok((LuaValue::Nil, Some(format!("{}: {}", name, msg.unwrap_or_default())), code))
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    t.set("exec", lua.create_function(exec)?)?;
    t.set("spawn", lua.create_function(spawn)?)?;
    t.set("exec_replace", lua.create_function(exec_replace)?)?;
    let _ = OsStrExt::as_bytes(std::ffi::OsStr::new(""));
    Ok(())
}
