// Illustrative policies, local to this page. No shell or account access.
// Minimum preset for automatic use. SSH keys and secret disclosure have
// separate gates, so even YOLO prompts unless the visitor sets a rule.
const read = 1, write = 2, separate = 3
const tools = {
  GitHub: [
    ['gh pr list', 'read PRs', 'read pull requests', read, 'GitHub read access · example/project'],
    ['gh pr create', 'open a PR', 'open a pull request', write, 'GitHub write access · example/project'],
    ['gh auth token', 'print your token', 'print your GitHub token', separate, 'Anyone with this token can use your GitHub account within its scope.']
  ],
  AWS: [
    ['aws s3 ls', 'list S3 buckets', 'list your S3 buckets', read, 'Read access · AWS profile “work”'],
    ['aws s3 rm s3://demo/log', 'delete an S3 object', 'delete log from the demo bucket', write, 'Write access · s3://demo/log']
  ],
  SSH: [
    ['git pull', 'pull over SSH', 'pull from example/project', separate, 'Git read · example/project · Key “work”'],
    ['git push', 'push over SSH', 'push to example/project', separate, 'Git push · example/project · Key “work”'],
    ['ssh deploy@staging', 'log in over SSH', 'log in to staging as deploy', separate, 'deploy@staging · Key “work”']
  ],
  Packages: [
    ['bru install node', 'install Node.js', 'install Node.js and its dependencies', write, 'Node.js and its dependencies · /opt/bru'],
    ['npm install -g typescript', 'install TypeScript', 'install TypeScript globally', write, 'Global npm install · /opt/bru']
  ]
}

const $ = selector => document.querySelector(selector)
const buttons = []
const agents = [...document.querySelectorAll('#agents button')]
const overrides = new Map(agents.map(item => [item.textContent, new Map()]))
let preset = 1
function defaultRule(level) {
  return preset >= level ? 'Allow' : 'Ask'
}
let agent = agents[0].textContent
let current
let selected

function button(text, action) {
  const element = document.createElement('button')
  element.textContent = text
  element.onclick = action
  return element
}

function show(index, decision) {
  selected = index
  const [command, question, verb, level, detail] = tools[current][index]
  const rule = overrides.get(agent).get(command) ?? defaultRule(level)
  $('#hint').textContent = overrides.get(agent).has(command)
    ? 'Custom rule for ' + agent + '. Choose Reset to use the preset.'
    : current === 'Packages' ? 'Pick an install to review. Nothing runs here.'
    : current === 'SSH' ? 'SSH keys have their own rules. Nothing runs here.'
    : 'Try a command or change a rule. Nothing runs here.'
  const ask = !decision && rule === 'Ask'
  buttons.forEach((item, i) => item.setAttribute('aria-pressed', i === index))
  $('#question').textContent = ask ? `Let ${agent} ${question}?` : decision || (rule === 'Allow' ? 'Allowed automatically' : 'Blocked automatically')
  $('#context').textContent = ask ? detail :
    agent + ' ' + ((decision ? decision === 'Allowed once' : rule === 'Allow') ? 'can ' : 'can’t ') + verb + '.'
  const actions = $('#actions')
  const focused = actions.contains(document.activeElement)
  const decide = result => () => show(index, result)
  const choices = []
  if (ask) {
    if (current === 'Packages') {
      choices.push(button('Cancel', decide('Denied once')), button('Install', decide('Allowed once')))
    } else {
      choices.push(button('Deny', decide('Denied once')),
        button('Always Allow ' + agent, () => {
          overrides.get(agent).set(command, 'Allow')
          choose(current, index)
        }),
        button('Allow Once', decide('Allowed once')))
    }
  } else if (decision) {
    choices.push(button('Try Again', () => show(index)))
  } else {
    choices.push(button('Next Command →', () => show((index + 1) % buttons.length)))
  }
  actions.replaceChildren(...choices)
  actions.lastChild.className = 'primary'
  if (focused) actions.firstChild.focus({preventScroll: true})
}

function choose(tool, indexToShow) {
  current = tool
  for (const tab of $('.tools').children) tab.setAttribute('aria-pressed', tab.textContent === tool)
  buttons.length = 0
  $('#commands').replaceChildren()
  const packages = tool === 'Packages'
  tools[tool].forEach(([command, , , level], index) => {
    const row = document.createElement('div')
    const run = button(command, () => show(index))
    buttons.push(run)
    row.append(run)
    if (!packages) {
      const select = document.createElement('select')
      select.setAttribute('aria-label', agent + ' rule for ' + command)
      const rules = overrides.get(agent)
      const fallback = defaultRule(level)
      for (const rule of ['Allow', 'Ask', 'Deny']) select.add(new Option(rule, rule))
      select.add(new Option('Reset', 'default'))
      select.value = select.className = rules.get(command) ?? fallback
      select.onchange = () => {
        if (select.value === 'default' || select.value === fallback) rules.delete(command)
        else rules.set(command, select.value)
        select.value = select.className = rules.get(command) ?? fallback
        show(index)
      }
      row.append(select)
    } else {
      const badge = document.createElement('span')
      badge.textContent = badge.className = defaultRule(level)
      row.append(badge)
    }
    $('#commands').append(row)
  })
  show(indexToShow ?? 0)
}

for (const item of agents) {
  item.onclick = () => {
    agent = item.textContent
    for (const other of agents) other.setAttribute('aria-pressed', other === item)
    choose(current, selected)
  }
}
for (const tool of Object.keys(tools)) $('.tools').append(button(tool, () => choose(tool)))
current = 'GitHub'

// The release page remains the fallback if the GitHub API is unavailable.
fetch('https://api.github.com/repos/irnbru-pm/irnbru/releases/latest')
  .then(response => response.ok ? response.json() : null)
  .then(release => {
    const dmg = release?.assets.find(asset => asset.name.endsWith('.dmg'))
    if (dmg) for (const link of document.querySelectorAll('.download')) link.href = dmg.browser_download_url
  })
  .catch(() => {})

// The dial sets defaults. Explicit per-agent decisions survive preset changes.
const presets = [
  ['Ask every time, even for reads.', 'Matching approvals aren’t remembered.'],
  ['Ask before making changes.', 'Remember matching approvals for 5 minutes.'],
  ['Even deletes go through.', 'Remember matching approvals for 10 minutes.']
]
const options = [...document.querySelectorAll('.dial input')]
function previewPreset(option) {
  preset = Number(option.value)
  const [summary, duration] = presets[preset]
  const name = option.parentElement.textContent
  $('#mode').textContent = name
  $('#baseline').textContent = name + (preset >= write
    ? ' already allows AWS writes. Try Sensible to limit what ChatGPT can do.'
    : ' asks before AWS writes. Make an exception for one script.')
  choose(current, selected)
  option.checked = true
  $('.outcome h3').textContent = summary
  $('.outcome p').textContent = duration
  const levels = [read, write, write, separate]
  document.querySelectorAll('.outcome dd').forEach((answer, i) => {
    answer.textContent = defaultRule(levels[i])
    answer.classList.toggle('allowed', answer.textContent === 'Allow')
  })
}
for (const option of options) option.onchange = () => previewPreset(option)
previewPreset($('.dial input:checked'))
$('#interactive').hidden = false
for (let tick = -10; tick <= 10; tick++) {
  const mark = document.createElement('i')
  mark.style.transform = `rotate(${tick * 6}deg)`
  $('.ticks').append(mark)
}
const knob = $('.knob')
function turn(event) {
  const box = knob.getBoundingClientRect()
  const x = event.clientX - box.left - box.width / 2
  const y = box.top + box.height / 2 - event.clientY
  if (Math.hypot(x, y) < box.width * .1) return
  const angle = Math.atan2(x, Math.max(0, y))
  const option = options[angle < -Math.PI/6 ? 0 : angle > Math.PI/6 ? 2 : 1]
  if (!option.checked) previewPreset(option)
}
knob.onpointerdown = event => {
  if (!event.isPrimary || event.button !== 0) return
  knob.setPointerCapture(event.pointerId)
  turn(event)
}
knob.onpointermove = event => {
  if (knob.hasPointerCapture(event.pointerId)) turn(event)
}

// Only simulate review and execution. The cluster is the sole editable byte range.
let cluster = 'staging'
let blessed = null
function renderScript(ran = false) {
  const approved = cluster === blessed
  $('#cluster').textContent = cluster
  $('#edit').textContent = 'Change to ' + (cluster === 'staging' ? 'production' : 'staging')
  $('#status').textContent = ran ? 'Deployed to ' + cluster + '.' :
    approved ? 'Ready for ChatGPT.' : blessed ? 'Script changed. Review required.' : 'Review it once.'
  $('#explain').textContent = ran
    ? 'No prompt. Change the cluster in the script and see what happens.'
    : approved ? 'ChatGPT can now run this version without another prompt.'
    : blessed ? 'You approved ' + blessed + '. The edit to ' + cluster + ' needs a new blessing.'
    : 'Review the AWS write permission and the ' + cluster + ' target. Endorse ChatGPT for this script.'
  $('#invocation').textContent = approved ? 'bru run ./deploy.sh' : 'bru bless ./deploy.sh'
  $('#step').textContent = approved ? (ran ? 'Run again' : 'Run as ChatGPT') :
    blessed ? 'Bless ' + cluster + ' for ChatGPT' : 'Bless for ChatGPT'
}
$('#step').onclick = () => {
  const canRun = cluster === blessed
  if (!canRun) blessed = cluster
  renderScript(canRun)
}
$('#edit').onclick = () => {
  cluster = cluster === 'staging' ? 'production' : 'staging'
  renderScript()
}
$('#reset').onclick = () => {
  cluster = 'staging'
  blessed = null
  renderScript()
}
renderScript()
