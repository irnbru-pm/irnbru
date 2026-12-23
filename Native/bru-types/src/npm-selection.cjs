// Both public launchers and the isolated preparer select from sealed trees.
const fs = require('node:fs')
const path = require('node:path')
const bundled = path.resolve(path.dirname(process.execPath), '../lib/node_modules/npm')
const candidate = '/opt/bru/opt/npm.npm/lib/node_modules/npm'
function selectNpm() {
  try {
    const root = fs.realpathSync(candidate)
    const { engines } = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'))
    const semver = require(path.join(bundled, 'node_modules/semver'))
    if (semver.satisfies(process.version, engines?.node || '*')) return root
  } catch (error) {
    if (error.code !== 'ENOENT') throw error
  }
  return bundled
}
function runNpm(tool, args) {
  const cli = path.join(selectNpm(), 'bin', tool + '-cli.js')
  process.execve(process.execPath, [process.execPath, cli, ...args], process.env)
}
