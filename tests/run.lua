local H = require("harness")
for _, f in ipairs({ "path", "text", "json", "fs", "proc", "env_ctx", "sig", "cli" }) do
  print("\n[" .. f .. "]")
  dofile("tests/test_" .. f .. ".lua")(H)
end
H.finish()
