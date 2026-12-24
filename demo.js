// Illustrative policies, local to this page. No shell or account access.
const tools = {
  GitHub: [
    ['gh pr list', 'Read pull requests?', 'read pull requests', 'Allow', 'GitHub read access · example/project'],
    ['gh pr create', 'Open a pull request?', 'open a pull request', 'Ask', 'GitHub write access · example/project'],
    ['gh auth token', 'Reveal your GitHub token?', 'print your GitHub token', 'Deny', 'Anyone with this token can use your GitHub account within its scope.']
  ],
  AWS: [
    ['aws s3 ls', 'List S3 buckets?', 'list your S3 buckets', 'Allow', 'Read access · AWS profile “work”'],
    ['aws s3 rm s3://demo/log', 'Delete an S3 object?', 'delete log from the demo bucket', 'Ask', 'Write access · s3://demo/log']
  ],
  SSH: [
    ['git pull', 'Allow Git pull over SSH?', 'pull from example/project', 'Allow', 'Git read · example/project · Key “work”'],
    ['git push', 'Allow Git push over SSH?', 'push to example/project', 'Ask', 'Git push · example/project · Key “work”'],
    ['ssh deploy@staging', 'Allow SSH login?', 'log in to staging as deploy', 'Deny', 'deploy@staging · Key “work”']
  ],
  Packages: [
    ['bru install node', 'Install Node.js?', 'install Node.js and its dependencies', 'Ask', 'Node.js and its dependencies · /opt/bru'],
    ['npm install -g typescript', 'Install TypeScript?', 'install TypeScript globally', 'Ask', 'Global npm install · /opt/bru']
  ]
}

const $ = selector => document.querySelector(selector)
const buttons = []
let current

function button(text, action) {
  const element = document.createElement('button')
  element.textContent = text
  element.onclick = action
  return element
}

function show(index, decision) {
  const [, question, verb, rule, detail] = tools[current][index]
  const ask = !decision && rule === 'Ask'
  buttons.forEach((item, i) => item.setAttribute('aria-pressed', i === index))
  $('#question').textContent = ask ? question : decision || (rule === 'Allow' ? 'Allowed automatically' : 'Blocked automatically')
  $('#context').textContent = ask ? detail :
    'Your agent ' + ((decision ? decision === 'Allowed once' : rule === 'Allow') ? 'can ' : 'can’t ') + verb + '.'
  const actions = $('#actions')
  const focused = actions.contains(document.activeElement)
  const decide = result => () => show(index, result)
  const choices = ask
    ? [button(current === 'Packages' ? 'Cancel' : 'Deny', decide('Denied once')),
       button(current === 'Packages' ? 'Install' : 'Allow Once', decide('Allowed once'))]
    : decision ? [button('Try Again', () => show(index))]
    : [button('Next Command →', () => show((index + 1) % buttons.length))]
  actions.replaceChildren(...choices)
  actions.lastChild.className = 'primary'
  if (focused) actions.firstChild.focus({preventScroll: true})
}

function choose(tool) {
  current = tool
  for (const tab of $('.tools').children) tab.setAttribute('aria-pressed', tab.textContent === tool)
  buttons.length = 0
  $('#commands').replaceChildren()
  const packages = tool === 'Packages'
  $('#hint').textContent = packages ? 'Pick an install to review. Nothing runs here.' : 'Try a command or change a rule. Nothing runs here.'
  tools[tool].forEach((example, index) => {
    const row = document.createElement('div')
    const run = button(example[0], () => show(index))
    buttons.push(run)
    row.append(run)
    if (!packages) {
      const select = document.createElement('select')
      select.setAttribute('aria-label', 'Demo rule for ' + example[0])
      for (const rule of ['Allow', 'Ask', 'Deny']) select.add(new Option(rule, rule))
      select.value = select.className = example[3]
      select.onchange = () => {
        example[3] = select.className = select.value
        show(index)
      }
      row.append(select)
    }
    $('#commands').append(row)
  })
  show(packages ? 0 : 1)
}

for (const tool of Object.keys(tools)) $('.tools').append(button(tool, () => choose(tool)))
choose('GitHub')
$('#interactive').hidden = false

// The release page remains the fallback if the GitHub API is unavailable.
fetch('https://api.github.com/repos/irnbru-pm/irnbru/releases/latest')
  .then(response => response.ok ? response.json() : null)
  .then(release => {
    const dmg = release?.assets.find(asset => asset.name.endsWith('.dmg'))
    if (dmg) for (const link of document.querySelectorAll('.download')) link.href = dmg.browser_download_url
  })
  .catch(() => {})
