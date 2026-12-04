// bin/project-spaces-app against a made-up home folder: a project's copy gets
// its own data folders and the app's settings, its stand-in config folder keeps
// up with the real one, and launcher entries are pointed at it and put back.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const { execFileSync } = require("node:child_process")

const SCRIPT = path.join(__dirname, "..", "bin", "project-spaces-app")
const usable = ["bash", "jq"].every(tool => {
  try {
    execFileSync("sh", ["-c", "command -v " + tool], { stdio: "ignore" })
    return true
  } catch (error) {
    return false
  }
})

const made = []
test.after(() => {
  for (const root of made) fs.rmSync(root, { recursive: true, force: true })
})

function setUp() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "project-spaces-app-"))
  made.push(root)
  const home = path.join(root, "home")
  const write = (file, content) => {
    fs.mkdirSync(path.dirname(path.join(home, file)), { recursive: true })
    fs.writeFileSync(path.join(home, file), content)
  }

  // An app that writes down what it was started with.
  const app = path.join(root, "fakeapp")
  fs.writeFileSync(app, "#!/bin/sh\n{ echo \"args=$*\"; echo \"pwd=$PWD\"; env; } > \"$FAKEAPP_OUT\"\n", { mode: 0o755 })

  write(".config/gh/hosts.yml", "token\n")
  write(".config/mimeapps.list", "real\n")
  write(".config/fakeapp/SingletonLock", "lock\n")
  write(".fakeapp/settings.json", "{}\n")
  write(".fakeapp/secrets/key", "secret\n")
  write("Work/orbit/README", "")
  write(".local/share/applications/fakeapp.desktop",
    "[Desktop Entry]\nName=Fake\nExec=\"" + app + "\" %U\nType=Application\n\n[Desktop Action new]\nExec=\"" + app + "\" --new\n")
  write(".local/state/omarchy-spaces/state.json", JSON.stringify({
    current: "Orbit",
    spaces: { Orbit: { dir: home + "/Work/orbit", pinned: 1 }, Acme: { dir: home + "/Work/acme", pinned: 2 } },
  }))
  write(".local/state/omarchy-spaces/apps.json", JSON.stringify({
    recipes: {
      fakeapp: {
        class: "fakeapp",
        entries: ["fakeapp"],
        data: [home + "/.config/fakeapp"],
        homes: { FAKEAPP_HOME: home + "/.fakeapp" },
        env: { FAKEAPP_NO_UPDATE: "1" },
        seed: [home + "/.fakeapp/settings.json"],
      },
    },
    spaces: { Orbit: ["fakeapp"] },
  }))

  const env = Object.assign({}, process.env, { HOME: home, FAKEAPP_OUT: path.join(root, "out") })
  for (const name of ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME"]) {
    delete env[name]
  }
  const run = (...args) => execFileSync("bash", [SCRIPT, ...args], { env, encoding: "utf8" })
  const started = () => {
    const lines = fs.readFileSync(path.join(root, "out"), "utf8").split("\n")
    const values = {}
    for (const line of lines) {
      const at = line.indexOf("=")
      if (at > 0) values[line.slice(0, at)] = line.slice(at + 1)
    }
    return values
  }
  const copy = path.join(home, ".local/share/omarchy-spaces/apps/fakeapp/Orbit")
  return { root, home, app, run, started, copy }
}

test("a project's copy runs with its own folders and your settings", { skip: !usable }, () => {
  const { home, app, run, started, copy } = setUp()
  run("--space", "Orbit", "fakeapp", "--", app, "fake://link")
  const values = started()

  assert.equal(values.args, "fake://link")
  assert.equal(values.pwd, home + "/Work/orbit")
  assert.equal(values.XDG_CONFIG_HOME, copy + "/config")
  assert.equal(values.FAKEAPP_HOME, copy + "/home/.fakeapp")
  assert.equal(values.FAKEAPP_NO_UPDATE, "1")
  assert.equal(values.OMARCHY_SPACE, "Orbit")

  // Its own app folder, empty; links back to everything else.
  assert.deepEqual(fs.readdirSync(copy + "/config/fakeapp"), [])
  assert.equal(fs.readlinkSync(copy + "/config/gh"), home + "/.config/gh")
  // Settings named in the recipe, but nothing else of yours.
  assert.equal(fs.readFileSync(copy + "/home/.fakeapp/settings.json", "utf8"), "{}\n")
  assert.equal(fs.existsSync(copy + "/home/.fakeapp/secrets"), false)
})

test("anywhere else the app starts as it was", { skip: !usable }, () => {
  const { app, run, started } = setUp()
  run("--space", "Acme", "fakeapp", "--", app)
  assert.equal(started().OMARCHY_SPACE, undefined)
  run("--space", "", "fakeapp")
  assert.equal(started().XDG_CONFIG_HOME, undefined)
})

test("the stand-in config folder keeps up with the real one", { skip: !usable }, () => {
  const { home, app, run, copy } = setUp()
  run("--space", "Orbit", "fakeapp", "--", app)

  fs.rmSync(copy + "/config/mimeapps.list")
  fs.writeFileSync(copy + "/config/mimeapps.list", "saved over the link\n")
  fs.mkdirSync(copy + "/config/newtool")
  fs.rmSync(home + "/.config/gh", { recursive: true })
  fs.mkdirSync(home + "/.config/fish")
  fs.writeFileSync(home + "/.fakeapp/settings.json", "changed\n")
  run("--space", "Orbit", "fakeapp", "--", app)

  assert.equal(fs.readlinkSync(copy + "/config/mimeapps.list"), home + "/.config/mimeapps.list")
  assert.equal(fs.readFileSync(copy + "/replaced/config/mimeapps.list", "utf8"), "saved over the link\n")
  assert.equal(fs.readlinkSync(copy + "/config/newtool"), home + "/.config/newtool")
  assert.equal(fs.existsSync(copy + "/config/gh"), false)
  assert.equal(fs.readlinkSync(copy + "/config/fish"), home + "/.config/fish")
  assert.equal(fs.readFileSync(copy + "/home/.fakeapp/settings.json", "utf8"), "{}\n")
})

test("launcher entries are pointed here and put back", { skip: !usable }, () => {
  const { home, run } = setUp()
  const entry = home + "/.local/share/applications/fakeapp.desktop"
  const original = fs.readFileSync(entry, "utf8")

  run("sync")
  const pointed = fs.readFileSync(entry, "utf8")
  assert.match(pointed, /^Exec=sh -c '.*project-spaces-app.* fakeapp -- "\$@".*' project-spaces ".*fakeapp" %U$/m)
  assert.match(pointed, /^X-Project-Spaces-Exec=".*fakeapp" %U$/m)
  assert.match(pointed, /^Exec=".*fakeapp" --new$/m)
  run("sync")
  assert.equal(fs.readFileSync(entry, "utf8"), pointed)

  const apps = home + "/.local/state/omarchy-spaces/apps.json"
  fs.writeFileSync(apps, JSON.stringify({ recipes: {}, spaces: {} }))
  run("sync")
  assert.equal(fs.readFileSync(entry, "utf8"), original)
})

test("a project name with spaces gets a folder without them", { skip: !usable }, () => {
  const { home, app, run, started } = setUp()
  const file = home + "/.local/state/omarchy-spaces/apps.json"
  const apps = JSON.parse(fs.readFileSync(file, "utf8"))
  apps.spaces["Acme Corp"] = ["fakeapp"]
  fs.writeFileSync(file, JSON.stringify(apps))

  run("--space", "Acme Corp", "fakeapp", "--", app)
  const values = started()
  assert.equal(values.OMARCHY_SPACE, "Acme Corp")
  assert.equal(values.XDG_CONFIG_HOME, home + "/.local/share/omarchy-spaces/apps/fakeapp/Acme-Corp/config")

  const records = home + "/.local/state/omarchy-spaces/copies"
  const [record] = fs.readdirSync(records)
  assert.match(fs.readFileSync(path.join(records, record), "utf8"), /^Acme Corp\tfakeapp\t\d+\n$/)
})
