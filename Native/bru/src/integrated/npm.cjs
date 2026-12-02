// Embedded in bru and evaluated by the Node generation selected by the helper.
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { spawnSync } = require('node:child_process')

const [tool, ...args] = process.argv.slice(1)
const bundled = path.resolve(path.dirname(process.execPath), '../lib/node_modules/npm')
const home = os.homedir()
const state = path.join(home, '.local/share/irnbru/npm')
const current = path.join(state, 'current')
const prefix = path.join(home, '.local/share/irnbru/npm-global')
function defaultPrefix() {
  if (process.env.npm_config_prefix || process.env.NPM_CONFIG_PREFIX) return
  const userconfig = process.env.npm_config_userconfig || process.env.NPM_CONFIG_USERCONFIG ||
    path.join(home, '.npmrc')
  try {
    const ini = require(path.join(bundled, 'node_modules/ini'))
    if ('prefix' in ini.parse(fs.readFileSync(userconfig, 'utf8'))) return
  } catch (error) {
    if (error.code !== 'ENOENT') throw error
  }
  process.env.npm_config_prefix = prefix
}

function entry(root, name) {
  return path.join(root, 'bin', name + '-cli.js')
}

function compatible(root) {
  const manifest = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'))
  const semver = require(path.join(bundled, 'node_modules/semver'))
  return manifest.name === 'npm' && semver.satisfies(process.version, manifest.engines?.node || '*') &&
    ['npm', 'npx'].every(name => fs.statSync(entry(root, name)).isFile())
}

function selected() {
  try {
    // Resolve once. A simultaneous update may replace the pointer.
    const root = fs.realpathSync(current)
    if (compatible(root)) return root
  } catch (error) {
    if (error.code !== 'ENOENT') throw error
  }
  return bundled
}

function update(active, options) {
  fs.mkdirSync(state, { recursive: true, mode: 0o700 })
  const stage = fs.mkdtempSync(path.join(state, 'release-'))
  let activated = false
  try {
    const result = spawnSync(process.execPath, [entry(active, 'npm'), '--prefix', stage, '--ignore-scripts',
      '--engine-strict', ...args], { stdio: 'inherit' })
    if (result.error) throw result.error
    if (result.status !== 0) return result.status ?? (128 + os.constants.signals[result.signal])
    if (options['dry-run']) return 0
    const distribution = path.join(stage, 'lib/node_modules/npm')
    if (!compatible(distribution)) throw Error('Downloaded npm is incompatible with this Node.')
    const pointer = path.join(stage, '.activate')
    fs.symlinkSync(distribution, pointer)
    fs.renameSync(pointer, current)
    activated = true
    return 0
  } finally {
    if (!activated) fs.rmSync(stage, { recursive: true, force: true })
  }
}

// Let npm interpret aliases and option arguments. An explicit destination
// belongs to the caller. Only a standalone install of npm selects a release.
function selfUpdate() {
  if (tool !== 'npm' || !args.some(arg => /^npm(?:@.+)?$/.test(arg))) return
  const dependencies = path.join(bundled, 'node_modules')
  const { definitions, shorthands } = require(path.join(dependencies, '@npmcli/config/lib/definitions'))
  const types = Object.fromEntries(Object.entries(definitions).map(([key, value]) => [key, value.type]))
  const options = require(path.join(dependencies, 'nopt'))(types, shorthands, args, 0)
  if (!(options.global || options.location === 'global') || options.prefix || options.help || options.version) return
  const [command, ...packages] = options.argv.remain
  if (packages.length !== 1 || !/^npm(?:@.+)?$/.test(packages[0])) return
  const { deref } = require(path.join(bundled, 'lib/utils/cmd-list.js'))
  return { command: deref(command), options }
}

defaultPrefix()
const action = selfUpdate()
if (action?.command === 'install') {
  process.exitCode = update(selected(), action.options)
} else if (action?.command === 'uninstall') {
  if (!action.options['dry-run']) fs.rmSync(current, { force: true })
} else {
  const cli = entry(selected(), tool)
  process.execve(process.execPath, [process.execPath, cli, ...args], process.env)
}
