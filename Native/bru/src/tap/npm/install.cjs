// No sockets or subprocesses are available in this process. Interpose only on
// npm's HTTP transport, below its registry resolution, cache and SRI checks.
const fs = require('node:fs')
fs.readFileSync(0) // Wait for a verified archive and a formula build request.
const path = require('node:path')
const {createRequire} = require('node:module')
const job = process.argv[1]
const work = path.join(job, 'npm-work')
const npmRoot = path.resolve(path.dirname(process.execPath), '../lib/node_modules/npm')
const npmRequire = createRequire(path.join(npmRoot, 'package.json'))
const transport = createRequire(npmRequire.resolve('make-fetch-happen')).resolve('minipass-fetch')
const fetch = require(transport)
let sequence = 0
const brokered = async request => {
  if (request.method !== 'GET') throw Error('npm requires a read-only registry')
  const index = sequence++
  const signal = path.join(work, 'request-' + index)
  fs.writeFileSync(signal + '.tmp', request.url, {flag: 'wx'})
  fs.renameSync(signal + '.tmp', signal)
  const reply = path.join(job, 'npm-replies', String(index))
  while (!fs.existsSync(reply)) await new Promise(resolve => setTimeout(resolve, 10))
  return new fetch.Response(fs.createReadStream(reply), {url: request.url, status: 200})
}
require.cache[transport].exports = Object.assign(brokered, fetch)

async function main() {
  process.chdir(work)
  const Npm = require(path.join(npmRoot, 'lib/npm.js'))
  const base = ['--ignore-scripts', '--no-audit', '--no-fund', '--no-update-notifier',
    '--allow-git=none', '--allow-remote=none', '--allow-directory=none', '--allow-file=root',
    '--min-release-age=1', '--cache=' + path.join(work, 'cache'), '--loglevel=error']
  async function run(command, args) {
    const npm = new Npm({argv: [command, ...base, ...args]})
    try {
      await npm.load()
      await npm.exec(command, npm.argv.slice(0))
    } finally { npm.unload() }
  }
  // Pack the actual buildpath. Formula edits made before the install are honored.
  await run('pack', [path.join(job, 'archive'), '--pack-destination=' + work])
  const tarballs = fs.readdirSync(work).filter(name => name.endsWith('.tgz'))
  if (tarballs.length !== 1) throw Error('expected one packed npm distribution')
  await run('install', ['--global', '--install-strategy=hoisted', '--prefix=' + path.join(work, 'prefix'), path.join(work, tarballs[0])])
}
main().catch(error => { console.error(error); process.exitCode = 1 })
