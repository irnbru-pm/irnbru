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
const agents = { GitHub: 'ChatGPT', AWS: 'Claude', SSH: 'Zed', Packages: 'Rex' }
const overrides = new Map()
let preset = 1
function defaultRule(level) {
  return preset >= level ? 'Allow' : 'Ask'
}
let agent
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
  const rule = overrides.get(command) ?? defaultRule(level)
  $('#hint').textContent = overrides.has(command)
    ? 'Custom rule for ' + agent + '. Choose Reset to use the preset.'
    : current === 'Packages' ? 'Pick an install to review.'
    : current === 'SSH' ? 'SSH keys have their own rules.'
    : 'Try a command or change a rule.'
  const ask = !decision && rule === 'Ask'
  $('.prompt').classList.toggle('notification', !ask)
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
          overrides.set(command, 'Allow')
          choose(current, index)
        }),
        button('Allow Once', decide('Allowed once')))
    }
  }
  actions.replaceChildren(...choices)
  if (ask) actions.lastChild.className = 'primary'
  if (focused) buttons[index].focus({preventScroll: true})
}

function choose(tool, indexToShow) {
  current = tool
  agent = agents[tool]
  $('#agent').textContent = agent
  $('#agent-icon').src = 'marks/' + agent + '.png'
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
      const fallback = defaultRule(level)
      for (const rule of ['Allow', 'Ask', 'Deny']) select.add(new Option(rule, rule))
      select.add(new Option('Reset', 'default'))
      select.value = select.className = overrides.get(command) ?? fallback
      select.onchange = () => {
        if (select.value === 'default' || select.value === fallback) overrides.delete(command)
        else overrides.set(command, select.value)
        select.value = select.className = overrides.get(command) ?? fallback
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
  $('.fingerprint span').textContent = preset >= write
    ? 'YOLO lets verified agents install without asking'
    : 'Everything installs as root, gated behind your fingerprint.'
  if ($('#invocation').textContent) notePreset()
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

// The pending command becomes part of the scrollback only on submission.
const transcript = $('.transcript')
const historyLog = $('#history')
const commentary = $('#pending .comment')
const invocation = $('#invocation')
let cluster, blessed, action

function line(text, className) {
  const row = document.createElement('div')
  row.className = className
  row.textContent = text
  return row
}

function scrollToPrompt() {
  transcript.scrollTop = transcript.scrollHeight
}

function notePreset() {
  const name = $('#mode').textContent
  const note = preset >= write ? 'already allows AWS writes.' : 'asks before AWS writes.'
  historyLog.append(line('# ' + name + ' ' + note, 'comment'))
  scrollToPrompt()
}

function promptScript(result) {
  const next = cluster === 'staging' ? 'production' : 'staging'
  $('#cluster').textContent = cluster
  $('#edit').textContent = 'Change to ' + next
  let comment, command
  if (result === 'deployed') {
    action = 'edit'
    comment = 'No prompt. Try ' + next + '.'
    command = 'vim ./deploy.sh'
  } else if (blessed && result !== 'blocked') {
    action = 'run'
    comment = cluster === blessed ? 'Let ChatGPT deploy to ' + cluster + '.' : 'Can ChatGPT still run it?'
    command = 'bru run ./deploy.sh'
  } else {
    action = 'bless'
    comment = blessed ? 'Review the change first.' :
      'Bless ' + cluster + ' for ChatGPT (AWS write).'
    command = 'bru bless ./deploy.sh'
  }
  commentary.textContent = '# ' + comment
  invocation.textContent = '$ ' + command
  scrollToPrompt()
}

function changeCluster() {
  cluster = cluster === 'staging' ? 'production' : 'staging'
  if (action !== 'edit') historyLog.append(line('# Changed --cluster to ' + cluster + '.', 'comment'))
  promptScript()
}

function submitCommand() {
  const entry = document.createElement('div')
  entry.append(commentary.cloneNode(true), line(invocation.textContent, 'command'))
  historyLog.append(entry)
  if (action === 'edit') {
    changeCluster()
  } else if (action === 'bless') {
    blessed = cluster
    entry.append(line('blessed', 'output'))
    promptScript()
  } else if (cluster === blessed) {
    entry.append(line('ACTIVE', 'output'))
    promptScript('deployed')
  } else {
    entry.append(line('Blessed Script changed. Run bru bless PATH to review the update.', 'error'))
    promptScript('blocked')
  }
}

function resetScript() {
  cluster = 'staging'
  blessed = null
  historyLog.replaceChildren()
  notePreset()
  promptScript()
}

$('#step').onclick = event => {
  event.currentTarget.focus({preventScroll: true})
  submitCommand()
}
transcript.onkeydown = event => {
  if (event.target === transcript && event.key === 'Enter' && !event.repeat) submitCommand()
}
$('#edit').onclick = changeCluster
$('#reset').onclick = resetScript
resetScript()
