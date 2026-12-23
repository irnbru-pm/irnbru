const [tool, ...args] = process.argv.slice(1)
const dependencies = path.join(bundled, 'node_modules')
async function globalChange() {
  if (tool !== 'npm') return
  const { deref } = require(path.join(bundled, 'lib/utils/cmd-list.js'))
  const changesPackage = arg => ['install', 'uninstall'].includes(deref(arg))
  if (!args.some(changesPackage)) return
  const Config = require(path.join(dependencies, '@npmcli/config'))
  const definitions = require(path.join(dependencies, '@npmcli/config/lib/definitions'))
  const config = new Config({ ...definitions, npmPath: selectNpm(), env: { ...process.env },
    argv: [process.execPath, 'npm', ...args], warn: false })
  await config.load()
  if (!(config.get('global') || config.get('location') === 'global') ||
      config.get('help') || config.get('version') || config.get('dry-run')) return
  const [verb, ...packages] = config.parsedArgv.remain
  if (!verb || !changesPackage(verb)) return
  const command = deref(verb)
  for (const key of Object.keys(config.data.get('cli').data)) {
    if (!['global', 'location'].includes(key)) throw Error('Unsupported option for protected npm publication: ' + key)
  }
  if (!packages.length) throw Error('Specify the registry package to ' + command)
  const parse = require(path.join(dependencies, 'npm-package-arg'))
  const specs = []
  for (const spec of packages) {
    const value = parse(spec)
    if (!value.registry || !['tag', 'version', 'range'].includes(value.type) || !value.name) {
      throw Error('Protected global installs require a named registry package: ' + spec)
    }
    const registry = (value.scope && config.get(value.scope + ':registry')) || config.get('registry')
    if (command === 'install' && new URL(registry).href !== 'https://registry.npmjs.org/') {
      throw Error('Protected npm publication requires the public npm registry for ' + value.name)
    }
    if (command === 'install' && value.name === 'npm') {
      const active = require(path.join(selectNpm(), 'package.json')).version
      const pacote = require(path.join(dependencies, 'pacote'))
      const resolved = value.type === 'version' ? value.fetchSpec :
        (await pacote.manifest(spec, { ...config.flat, registry, preferOnline: true, before: new Date(Date.now() - 86400000) })).version
      if (resolved === active) {
        console.log('npm@' + active + ' is already current.')
        continue
      }
      specs.push('npm@' + resolved)
    } else {
      specs.push(command === 'install' ? spec : value.name)
    }
  }
  return [command, ...specs]
}

async function main() {
  const change = await globalChange()
  if (change) {
    if (change.length === 1) return
    const bru = '/opt/bru/bin/bru'
    process.execve(bru, [bru, '--npm', ...change], process.env)
  } else {
    process.env.PREFIX ??= '/opt/bru'
    runNpm(tool, args)
  }
}

main().catch(error => { console.error('npm: ' + error.message); process.exitCode = 1 })
