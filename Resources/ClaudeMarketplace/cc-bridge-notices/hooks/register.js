// The row uses receipt metadata only. Claude receives the body through its usual hook.
function senderName(from) {
  const name = from?.name || 'cc-pets'
  if (from?.nameSource !== 'generated') return name
  const animal = /^[^.]+\.[^.]+\.([a-z]+\d*)$/.exec(name)
  return animal ? animal[1] : name
}

const rows = new Map()
let state

async function locate($) {
  if (!state) {
    const home = await $.env.get('CC_PETS_HOME') || (await $.env.get('HOME')) + '/.cc-pets'
    state = JSON.parse(await $.fs.read(home + '/bridge-cli.json'))
  }
  return state
}

async function place($, session, receipt) {
  const id = receipt.id
  if (rows.has(id) || receipt.to?.session !== session || receipt.to?.provider !== 'Claude' ||
      receipt.to.gateway || !receipt.summary) return
  const sender = senderName(receipt.from)
  const line = state.noticeFormat.replace(/\{(sender|summary)\}/g,
    (_, field) => field === 'sender' ? sender : receipt.summary)
  rows.set(id, line)
  try {
    const result = await $.ui.place({ id })
    if (!result.isPlaced) await $.ui.log(line)
  } catch (error) {
    rows.delete(id)
    throw error
  }
}

export function register(on) {
  let timer
  // The watcher exits first. Wait for Claude to append its own feedback row before
  // placing the corresponding summaries. A single wake can deliver several envelopes.
  on('session.append', { door: 'prompt' }, async ($, e, next) => {
    const result = await next(e)
    if (e.agentId || e.origin.kind !== 'task-notification') return result
    for (const block of e.message.content) {
      if (block.type !== 'text') continue
      const headers = block.text.matchAll(/\[cc-pets [^\]\n]+\] from=[^\n]+ id=([a-z0-9]+)(?=\r?\n|$)/g)
      for (const header of headers) {
        try {
          const locator = await locate($)
          const receipt = JSON.parse(await $.fs.read(locator.stateDirectory + '/sent/' + header[1] + '.json'))
          await place($, await $.session.id(), receipt)
        } catch {
          // An unavailable receipt or display must not interrupt the model turn.
        }
      }
    }
    return result
  })

  // With wake disabled there is no feedback row. Preserve notice delivery for that
  // case and for messages claimed by a prompt hook or check_inbox instead of the watcher.
  on('session.start', async ($, e, next) => {
    const since = await $.clock.now()
    let lastChange = -1
    let polling = false
    timer?.cancel()
    timer = $.clock.every(350, async () => {
      if (polling) return
      polling = true
      try {
        const locator = await locate($)
        const directory = locator.stateDirectory + '/sent'
        const change = (await $.fs.stat(directory)).mtimeMs
        if (change === lastChange) return
        const session = await $.session.id()
        const entries = (await $.fs.list(directory)).filter(entry => entry.kind === 'file' &&
          /^[a-z0-9]+\.json$/.test(entry.name) && entry.mtimeMs >= Math.max(since, lastChange) - 2)
        const receipts = []
        for (const entry of entries) {
          if (rows.has(entry.name.slice(0, -5))) continue
          const receipt = JSON.parse(await $.fs.read(directory + '/' + entry.name))
          if (receipt.createdAt >= since && receipt.to?.session === session) receipts.push(receipt)
        }
        receipts.sort((a, b) => (a.inboxSequence || 0) - (b.inboxSequence || 0) || a.id.localeCompare(b.id))
        const rewakes = []
        for (const receipt of receipts) {
          if (receipt.status === 'delivered' && receipt.transport?.kind === 'claude-rewake') {
            rewakes.push(receipt)
          } else if ((receipt.noWake && receipt.status === 'pending') || receipt.status === 'delivered') {
            await place($, session, receipt)
          }
        }
        // Give the prompt event priority. Recover a missing batch in the same inbox order.
        if (rewakes.length) $.clock.after(1500, async () => {
          if (await $.session.id() !== session) return
          for (const receipt of rewakes) await place($, session, receipt)
        })
        lastChange = change
      } finally {
        polling = false
      }
    })
    return next(e)
  })

  on('ui.render', { component: 'Placed' }, async ($, e, next) => {
    if (e.props.plugin !== $.plugin.name || !rows.has(e.props.id)) return next(e)
    const { Text } = $.ui.resolve(e)
    return Text({ children: ['● ' + rows.get(e.props.id)] })
  })
}
