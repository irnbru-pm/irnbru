const [tool, ...args] = process.argv.slice(1)
const dependencies = path.join(bundled, 'node_modules')
function globalChange() {
  if (tool !== 'npm') return
  const { definitions, shorthands } = require(path.join(dependencies, '@npmcli/config/lib/definitions'))
  const types = Object.fromEntries(Object.entries(definitions).map(([key, value]) => [key, value.type]))
  const options = require(path.join(dependencies, 'nopt'))(types, shorthands, args, 0)
  if (!(options.global || options.location === 'global') || options.help || options.version || options['dry-run']) return
  const [verb, ...packages] = options.argv.remain
  const { deref } = require(path.join(bundled, 'lib/utils/cmd-list.js'))
  const command = deref(verb || '')
  if (!['install', 'uninstall'].includes(command)) return
  for (const key of Object.keys(options)) {
    if (!['argv', 'global', 'location'].includes(key)) throw Error('Unsupported option for protected npm publication: ' + key)
  }
  if (!packages.length) throw Error('Specify the registry package to ' + command)
  const parse = require(path.join(dependencies, 'npm-package-arg'))
  const specs = packages.map(spec => {
    const value = parse(spec)
    if (!value.registry || !['tag', 'version', 'range'].includes(value.type) || !value.name) {
      throw Error('Protected global installs require a named registry package: ' + spec)
    }
    return command === 'install' ? spec : value.name
  })
  return [command, ...specs]
}

const change = globalChange()
if (change) {
  const bru = '/opt/bru/bin/bru'
  process.execve(bru, [bru, '__npm', ...change], process.env)
} else {
  if (!process.env.npm_config_prefix && !process.env.NPM_CONFIG_PREFIX) process.env.npm_config_prefix = '/opt/bru'
  runNpm(tool, args)
}
