local H = require("harness")
local only = arg and arg[1]
for _, f in ipairs({
  "path", "text", "json", "errors", "fs", "proc", "pool", "pty", "env_ctx", "sig", "cli", "log",
  "time", "re", "hash", "formats", "http", "sys",
}) do
  if not only or only == f then
    print("\n[" .. f .. "]")
    dofile("tests/test_" .. f .. ".lua")(H)
  end
end
H.finish()
