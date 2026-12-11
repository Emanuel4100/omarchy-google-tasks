import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "i18n.js" as I18n
import "tasks.js" as Tasks

// Google Tasks in the bar: the open-task count on the icon, and a panel with
// Backlog / Ongoing / Completed tabs, search, priorities, descriptions, and
// add, check off, edit, park and delete.
//
// All Google traffic goes through the bundled `gtasks` CLI (stdlib Python, one
// JSON object per run). `snapshot` fetches the current list, and the list
// titled "Backlog" for the Backlog tab. Mutations run one at a time through
// `actionQueue` and update the UI optimistically, then a fresh snapshot
// reconciles. A snapshot that started before a mutation is discarded, so it
// can never undo an optimistic change.
//
// Priorities are a "!high"-style first line in the task's notes (the CLI
// splits them out as `priority` and `description`), so they sync to Google.
Panel {
  id: root
  moduleName: "emanuel.gtasks"
  ipcTarget: "emanuel.gtasks"
  manageIpc: false

  readonly property string helperPath: String(Qt.resolvedUrl("gtasks")).replace(/^file:\/\//, "")
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/gtasks"
  readonly property string tokenPath: root.stateDir + "/token.json"

  // `omarchy bar set` stores plain strings, so "false" must count as false too.
  readonly property bool showCount: String(root.setting("showCount", true)) !== "false"
  readonly property int refreshMinutes: Math.max(1, Math.min(120, Math.round(Number(root.setting("refreshMinutes", 5)) || 5)))

  readonly property string iconGlyph: String.fromCodePoint(0xf0756)
  readonly property string checkGlyph: String.fromCodePoint(0xf012c)
  readonly property string trashGlyph: String.fromCodePoint(0xf0a7a)
  readonly property string refreshGlyph: String.fromCodePoint(0xf0450)
  readonly property string webGlyph: String.fromCodePoint(0xf03cc)
  readonly property string prevGlyph: String.fromCodePoint(0xf0141)
  readonly property string nextGlyph: String.fromCodePoint(0xf0142)
  readonly property string editGlyph: String.fromCodePoint(0xf03eb)
  readonly property string expandGlyph: String.fromCodePoint(0xf0140)
  readonly property string collapseGlyph: String.fromCodePoint(0xf0143)
  readonly property string startGlyph: String.fromCodePoint(0xf040a)
  readonly property string parkGlyph: String.fromCodePoint(0xf03e4)

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // The panel's content, so a test harness can render it outside the shell.
  property alias panelContent: keyCatcher

  // ------------------------------------------------------------- strings

  readonly property var dateLocale: Qt.locale("en_US")

  function tr(key) {
    return I18n.tr(key, Array.prototype.slice.call(arguments, 1))
  }

  // ------------------------------------------------------------- priorities

  // Theme red / orange / yellow / blue, re-read when the theme changes.
  property var priorityColors: Tasks.themeColors("")
  readonly property string themeStamp: String(Commons.Color.background) + String(Commons.Color.foreground) + String(Commons.Color.accent) + String(Commons.Color.urgent)
  onThemeStampChanged: themeColorsFile.reload()

  readonly property var priorityLabels: ({
    critical: root.tr("priorityCritical"),
    high: root.tr("priorityHigh"),
    medium: root.tr("priorityMedium"),
    low: root.tr("priorityLow")
  })

  function priorityColor(p) {
    return root.priorityColors[Tasks.normalizePriority(p)]
  }

  function priorityLabel(p) {
    return root.priorityLabels[Tasks.normalizePriority(p)]
  }

  // ------------------------------------------------------------- state

  property var lists: []
  property var currentList: null
  property var backlogList: null
  property var openTasks: []
  property var backlogTasks: []
  // Completed tasks of both lists; completedCount counts past the ones loaded.
  property var completedTasks: []
  property int completedCount: 0
  property int fetchedAt: 0
  property int nowSec: Math.floor(Date.now() / 1000)
  property bool loading: false
  property bool loadedOnce: false
  property string errorText: ""
  property string errorCode: ""
  // A failed add/check/delete. Kept apart from errorText because the
  // reconciling snapshot right after would clear that before anyone read it.
  property string actionError: ""
  property bool awaitingAuth: false
  // Unix time Google will end the sign-in, when it said so (0 = no limit
  // known). Set means the OAuth app is most likely still in "Testing".
  property int refreshExpiresAt: 0

  // "backlog" | "ongoing" | "complete"; remembered in $XDG_STATE_HOME/gtasks/panel.json.
  property string activeTab: "ongoing"
  property string query: ""
  property string draftPriority: "medium"

  // Keyboard/mouse cursor over `rows`; -1 = none. `armedDelete` holds the id
  // of a task whose trash button was pressed once (press again to delete).
  property int cursor: -1
  property string armedDelete: ""
  property bool armedClear: false
  property var pendingIds: ({})
  property int tempSeq: 0
  property var expandedIds: ({})
  // The task being edited in its row, and the drafts typed so far.
  property string editingId: ""
  property string editTitle: ""
  property string editNotes: ""
  property string editPriority: "medium"
  // Rows playing their exit animation, id -> "done" | "undo" | "delete" |
  // "move". The arrays change only once the animation has finished.
  property var leaving: ({})

  readonly property bool signedOut: root.errorCode === "auth_required" || root.errorCode === "auth_expired"
    || root.errorCode === "setup_required"
  readonly property bool ready: root.loadedOnce && !root.signedOut
  readonly property int openCount: root.openTasks.length
  readonly property string highestOngoing: Tasks.highest(root.openTasks)
  readonly property color badgeColor: root.highestOngoing !== "" ? root.priorityColor(root.highestOngoing) : Commons.Color.accent
  readonly property string backlogId: root.backlogList ? root.backlogList.id : ""

  readonly property var ongoingView: Tasks.filter(Tasks.sortOpen(root.openTasks), root.query, root.priorityLabels)
  readonly property var backlogView: Tasks.filter(Tasks.sortOpen(root.backlogTasks), root.query, root.priorityLabels)
  readonly property var completeView: Tasks.filter(Tasks.sortDone(root.completedTasks), root.query, root.priorityLabels)
  readonly property var tabTasks: root.activeTab === "backlog" ? root.backlogView
    : root.activeTab === "complete" ? root.completeView : root.ongoingView

  // `key` lets the ScriptModel keep a row's delegate across updates, so an
  // exit animation isn't cut short when another row changes.
  readonly property var rows: root.tabTasks.map(function(t) { return { key: t.id, task: t } })

  function tabCount(tab) {
    if (tab === "backlog") return root.backlogView.length
    if (tab === "complete") return root.query === "" ? root.completedCount : root.completeView.length
    return root.ongoingView.length
  }

  function tabLabel(tab) {
    return tab === "backlog" ? root.tr("tabBacklog") : tab === "complete" ? root.tr("tabCompleted") : root.tr("tabOngoing")
  }

  // Where a new task goes: the Backlog tab adds to the backlog, the others
  // to the current list.
  readonly property string addTab: root.activeTab === "backlog" ? "backlog" : "ongoing"

  // ------------------------------------------------------------- text

  function tooltip() {
    if (root.errorCode === "setup_required") return root.tr("tooltipSetup")
    if (root.errorCode === "auth_required") return root.tr("tooltipSignedOut")
    if (root.errorCode === "auth_expired") return root.tr("tooltipExpired")
    if (!root.loadedOnce) return root.loading ? root.tr("tooltipLoading") : root.tr("appName")
    // The list's name is Google's (in the account's language); it is only
    // worth showing when there are lists to tell apart.
    var text = root.lists.length > 1 && root.currentList
      ? root.tr("tooltipCount", root.openCount, root.currentList.title)
      : root.tr("tooltipOpen", root.openCount)
    if (root.highestOngoing === "critical" || root.highestOngoing === "high")
      text += " · " + root.priorityLabel(root.highestOngoing)
    if (root.errorText !== "") text += root.tr("tooltipFailed")
    return text
  }

  function ageText() {
    var age = root.nowSec - root.fetchedAt
    if (age < 60) return root.tr("justNow")
    if (age < 3600) return root.tr("minAgo", Math.round(age / 60))
    return root.tr("hoursAgo", Math.round(age / 3600))
  }

  function headerMeta() {
    if (root.signedOut) return root.tr("notConnected")
    if (!root.loadedOnce) return root.loading ? root.tr("loading") : ""
    var status = root.loading ? root.tr("syncing") : root.tr("updated", root.ageText())
    return root.lists.length > 1 && root.currentList ? root.currentList.title + " · " + status : status
  }

  function emptyText() {
    if (Tasks.trim(root.query) !== "") return root.tr("noMatch", Tasks.trim(root.query))
    if (root.activeTab === "backlog") return root.tr("emptyBacklog")
    if (root.activeTab === "complete") return root.tr("emptyCompleted")
    return root.tr("emptyOngoing")
  }

  function dueInfo(task) {
    if (!task.due) return null
    var parts = task.due.split("-")
    var due = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]))
    var today = new Date()
    today.setHours(0, 0, 0, 0)
    var days = Math.round((due - today) / 86400000)
    var label = days === 0 ? root.tr("today") : days === 1 ? root.tr("tomorrow") : days === -1 ? root.tr("yesterday")
      : (days > 1 && days < 7) ? due.toLocaleDateString(root.dateLocale, "dddd")
      : due.toLocaleDateString(root.dateLocale, due.getFullYear() === today.getFullYear() ? "ddd d MMM" : "d MMM yyyy")
    return { label: label, overdue: days < 0 && !task.completed }
  }

  // ------------------------------------------------------------- helper runs

  property var actionQueue: []
  property bool actionRunning: false
  property int mutationSeq: 0
  property int snapshotSeq: 0
  property bool snapshotWanted: false
  property var snapshotArgs: []

  function parseResult(text) {
    try {
      var data = JSON.parse(String(text || "").trim())
      if (data && typeof data === "object") return data
    } catch (e) {
    }
    return { ok: false, error: root.tr("noResult"), code: "error" }
  }

  function refreshArgs() {
    return root.currentList ? ["snapshot", "--list", root.currentList.id] : ["snapshot"]
  }

  function refresh() {
    root.requestSnapshot(root.refreshArgs())
  }

  function requestSnapshot(args) {
    // A deferred `use` (list switch) also saves the choice; a plain refresh
    // arriving behind it must not drop that.
    if (!(root.snapshotWanted && root.snapshotArgs[0] === "use" && args[0] !== "use")) root.snapshotArgs = args
    // Also wait while a task is being edited: a fresh list could drop the
    // row under the fields. endEdit() runs it.
    if (snapshotProc.running || root.actionRunning || root.actionQueue.length > 0 || root.editingId !== "") {
      root.snapshotWanted = true
      return
    }
    root.snapshotWanted = false
    root.snapshotSeq = root.mutationSeq
    root.loading = true
    snapshotProc.args = root.snapshotArgs
    snapshotProc.command = ["python3", root.helperPath, "--json"].concat(root.snapshotArgs)
    snapshotProc.running = true
  }

  function applySnapshot(data) {
    root.loading = false
    if (root.snapshotSeq !== root.mutationSeq || root.snapshotWanted) {
      // A mutation started while this was in flight; its result may be stale.
      var again = root.snapshotWanted ? root.snapshotArgs : snapshotProc.args
      root.snapshotWanted = false
      Qt.callLater(root.requestSnapshot, again)
      return
    }
    if (!data.ok) {
      root.errorText = String(data.error || root.tr("unknownError"))
      root.errorCode = String(data.code || "error")
      return
    }
    var backlog = data.backlog && typeof data.backlog === "object" ? data.backlog : null
    root.errorText = ""
    root.errorCode = ""
    root.lists = data.lists || []
    root.currentList = data.list || null
    root.backlogList = backlog ? backlog.list : null
    root.openTasks = data.open || []
    root.backlogTasks = backlog ? (backlog.open || []) : []
    root.completedTasks = (data.completed || []).concat(backlog ? (backlog.completed || []) : [])
    root.completedCount = Number(data.completedCount || 0) + (backlog ? Number(backlog.completedCount || 0) : 0)
    root.refreshExpiresAt = Number(data.refreshExpiresAt || 0)
    root.fetchedAt = Number(data.fetched || 0)
    root.nowSec = Math.floor(Date.now() / 1000)
    root.loadedOnce = true
    root.awaitingAuth = false
    root.clampCursor()
  }

  function enqueue(args, onResult) {
    root.mutationSeq++
    var q = root.actionQueue.slice()
    q.push({ args: args, onResult: onResult })
    root.actionQueue = q
    root.pumpQueue()
  }

  function pumpQueue() {
    if (root.actionRunning || root.actionQueue.length === 0) return
    var job = root.actionQueue[0]
    root.actionRunning = true
    actionProc.onResult = job.onResult
    actionProc.command = ["python3", root.helperPath, "--json"].concat(job.args)
    actionProc.running = true
  }

  function finishAction(text) {
    var data = root.parseResult(text)
    var handler = actionProc.onResult
    var q = root.actionQueue.slice()
    q.shift()
    root.actionQueue = q
    root.actionRunning = false
    if (handler) handler(data)
    if (!data.ok) {
      if (data.code === "auth_required" || data.code === "auth_expired" || data.code === "setup_required") {
        root.errorText = String(data.error || "")
        root.errorCode = String(data.code)
      } else {
        root.actionError = data.code === "offline" ? root.tr("noConnection") : String(data.error || root.tr("unknownError"))
        actionErrorTimer.restart()
      }
    }
    if (root.actionQueue.length > 0) root.pumpQueue()
    else settleTimer.restart()
  }

  function listArgs() {
    return root.currentList ? ["--list-id", root.currentList.id] : []
  }

  function taskListArgs(task) {
    return task.list ? ["--list-id", task.list] : root.listArgs()
  }

  function setPending(id, on) {
    var p = Object.assign({}, root.pendingIds)
    if (on) p[id] = true
    else delete p[id]
    root.pendingIds = p
  }

  function setLeaving(id, kind) {
    var l = Object.assign({}, root.leaving)
    if (kind) l[id] = kind
    else delete l[id]
    root.leaving = l
  }

  // Busy rows ignore check/delete/edit/move until their change has gone through.
  function busy(task) {
    return !task || !!root.pendingIds[task.id] || !!root.leaving[task.id] || task.id.indexOf("pending-") === 0
  }

  function inBacklog(task) {
    return root.backlogId !== "" && task.list === root.backlogId
  }

  function findAnywhere(id) {
    var buckets = [root.openTasks, root.backlogTasks, root.completedTasks]
    for (var b = 0; b < buckets.length; b++) {
      var i = Tasks.findIndex(buckets[b], id)
      if (i >= 0) return buckets[b][i]
    }
    return null
  }

  function replaceTask(id, changes) {
    root.openTasks = Tasks.patched(root.openTasks, id, changes)
    root.backlogTasks = Tasks.patched(root.backlogTasks, id, changes)
    root.completedTasks = Tasks.patched(root.completedTasks, id, changes)
  }

  // Puts an open task in the bucket its `list` says, at the top.
  function placeOpen(task) {
    root.openTasks = Tasks.without(root.openTasks, task.id)
    root.backlogTasks = Tasks.without(root.backlogTasks, task.id)
    if (root.inBacklog(task)) root.backlogTasks = [task].concat(root.backlogTasks)
    else root.openTasks = [task].concat(root.openTasks)
  }

  // Runs fn after ms. The timer belongs to root, so the commit still happens
  // if the row that started the animation is gone by then.
  function after(ms, fn) {
    if (ms <= 0) fn()
    else delayTimer.createObject(root, { interval: ms, callback: fn, running: true })
  }

  // ------------------------------------------------------------- actions

  function addTask(title, notes, priority) {
    title = Tasks.trim(title)
    notes = Tasks.trim(notes)
    priority = Tasks.normalizePriority(priority)
    var toBacklog = root.addTab === "backlog"
    if (title === "" || (!toBacklog && !root.currentList)) return
    var tempId = "pending-" + (++root.tempSeq)
    var listId = toBacklog ? root.backlogId : root.currentList.id
    var temp = { id: tempId, list: listId, title: title, notes: "", description: notes, priority: priority,
                 due: "", completed: false, completedAt: "", parent: "", depth: 0 }
    if (toBacklog) root.backlogTasks = [temp].concat(root.backlogTasks)
    else root.openTasks = [temp].concat(root.openTasks)
    root.activeTab = root.addTab
    root.setPending(tempId, true)
    // Options first and the title after "--", so a title or notes starting
    // with "-" can't be read as an option.
    var args = ["add", "--priority", priority]
    if (notes !== "") args.push("--notes=" + notes)
    if (toBacklog) args = args.concat(root.backlogId !== "" ? ["--list-id", root.backlogId] : ["--backlog"])
    else args = args.concat(root.listArgs())
    args = args.concat(["--", title])
    root.enqueue(args, function(data) {
      root.setPending(tempId, false)
      if (data.ok && toBacklog && data.list) root.backlogList = data.list
      var inOpen = Tasks.findIndex(root.openTasks, tempId) >= 0
      if (data.ok && data.task) {
        var made = Object.assign({}, data.task)
        if (inOpen) root.openTasks = root.openTasks.map(function(t) { return t.id === tempId ? made : t })
        else root.backlogTasks = root.backlogTasks.map(function(t) { return t.id === tempId ? made : t })
      } else {
        root.openTasks = Tasks.without(root.openTasks, tempId)
        root.backlogTasks = Tasks.without(root.backlogTasks, tempId)
        if (addField.text === "") {
          addField.text = title
          addNotes.text = notes
        }
      }
    })
  }

  // The row plays its check-off animation (TaskRow transitions) while the
  // change is already on its way to Google; the task moves to its new tab
  // once the row has faded out.
  readonly property int doneAnimMs: Style.duration(620)
  readonly property int deleteAnimMs: Style.duration(340)
  readonly property int moveAnimMs: Style.duration(300)

  function setDone(task, done) {
    if (root.busy(task)) return
    root.setPending(task.id, true)
    root.setLeaving(task.id, done ? "done" : "undo")
    root.enqueue([done ? "done" : "undo", task.id].concat(root.taskListArgs(task)), function(data) {
      root.setPending(task.id, false)
    })
    root.after(root.doneAnimMs, function() { root.commitDone(task.id, done) })
  }

  function commitDone(id, done) {
    root.setLeaving(id, "")
    if (done) {
      // Gone already: the list was switched, or a snapshot moved it.
      var open = Tasks.findIndex(root.openTasks, id) >= 0 ? root.openTasks : root.backlogTasks
      var i = Tasks.findIndex(open, id)
      if (i < 0) return
      var finished = Object.assign({}, open[i], { completed: true, completedAt: new Date().toISOString(), depth: 0 })
      root.openTasks = Tasks.without(root.openTasks, id)
      root.backlogTasks = Tasks.without(root.backlogTasks, id)
      root.completedTasks = [finished].concat(root.completedTasks)
      root.completedCount++
    } else {
      var j = Tasks.findIndex(root.completedTasks, id)
      if (j < 0) return
      var reopened = Object.assign({}, root.completedTasks[j], { completed: false, completedAt: "" })
      root.completedTasks = Tasks.without(root.completedTasks, id)
      root.completedCount = Math.max(0, root.completedCount - 1)
      root.placeOpen(reopened)
    }
    root.clampCursor()
  }

  // Start (backlog -> current list) or park (current list -> backlog).
  // Google keeps the task id across lists.
  function moveTask(task) {
    if (root.busy(task) || task.completed || !root.currentList) return
    var toBacklog = !root.inBacklog(task)
    var args = ["move", task.id].concat(root.taskListArgs(task))
    if (!toBacklog) args = args.concat(["--to-id", root.currentList.id])
    else args = args.concat(root.backlogId !== "" ? ["--to-id", root.backlogId] : ["--to", "backlog"])
    root.armedDelete = ""
    root.setPending(task.id, true)
    root.setLeaving(task.id, "move")
    root.enqueue(args, function(data) {
      root.setPending(task.id, false)
      if (data.ok && toBacklog && data.list) {
        root.backlogList = data.list
        // The Backlog list may have just been made; point the task at it.
        root.replaceTask(task.id, { list: data.list.id })
      }
    })
    root.after(root.moveAnimMs, function() {
      root.setLeaving(task.id, "")
      var current = root.findAnywhere(task.id)
      if (!current || current.completed) return
      // backlogId is "" until Google answers when the list is being made.
      var listId = toBacklog ? root.backlogId : (root.currentList ? root.currentList.id : current.list)
      var moved = Object.assign({}, current, { list: listId, depth: 0 })
      root.openTasks = Tasks.without(root.openTasks, task.id)
      root.backlogTasks = Tasks.without(root.backlogTasks, task.id)
      if (toBacklog) root.backlogTasks = [moved].concat(root.backlogTasks)
      else root.openTasks = [moved].concat(root.openTasks)
      root.clampCursor()
    })
  }

  function deleteTask(task) {
    if (root.busy(task)) return
    if (root.armedDelete !== task.id) {
      root.armedDelete = task.id
      disarmTimer.restart()
      return
    }
    root.armedDelete = ""
    root.setLeaving(task.id, "delete")
    root.enqueue(["delete", task.id].concat(root.taskListArgs(task)), function(data) {})
    root.after(root.deleteAnimMs, function() { root.commitDelete(task.id) })
  }

  function commitDelete(id) {
    root.setLeaving(id, "")
    if (Tasks.findIndex(root.completedTasks, id) >= 0) {
      root.completedTasks = Tasks.without(root.completedTasks, id)
      root.completedCount = Math.max(0, root.completedCount - 1)
    }
    root.openTasks = Tasks.without(root.openTasks, id)
    root.backlogTasks = Tasks.without(root.backlogTasks, id)
    root.clampCursor()
  }

  // Deletes every completed task of the current list and the backlog from
  // Google. Asks once: the first press only arms it.
  function clearCompleted() {
    if (root.completedCount === 0 || !root.currentList) return
    if (!root.armedClear) {
      root.armedClear = true
      disarmTimer.restart()
      return
    }
    root.armedClear = false
    var args = ["clear", "--list-id", root.currentList.id]
    if (root.backlogId !== "") args = args.concat(["--list-id", root.backlogId])
    root.completedTasks = []
    root.completedCount = 0
    root.cursor = -1
    root.enqueue(args, function(data) {})
  }

  function setPriority(task, priority) {
    if (root.busy(task) || root.editingId !== "") return
    priority = Tasks.normalizePriority(priority)
    var old = task.priority
    if (priority === old) return
    root.replaceTask(task.id, { priority: priority })
    root.setPending(task.id, true)
    root.enqueue(["edit", task.id, "--priority", priority, "--notes=" + (task.description || "")].concat(root.taskListArgs(task)), function(data) {
      root.setPending(task.id, false)
      if (!data.ok) root.replaceTask(task.id, { priority: old })
    })
  }

  function toggleExpanded(id) {
    var e = Object.assign({}, root.expandedIds)
    if (e[id]) delete e[id]
    else e[id] = true
    root.expandedIds = e
  }

  function startEdit(task) {
    if (root.busy(task) || root.editingId !== "") return
    root.armedDelete = ""
    root.editTitle = task.title
    root.editNotes = task.description || ""
    root.editPriority = Tasks.normalizePriority(task.priority)
    root.editingId = task.id
  }

  // Enter, the pencil, closing the panel and changing tabs save; Esc doesn't.
  function saveEdit() {
    if (root.editingId === "") return
    var task = root.findAnywhere(root.editingId)
    if (!task) {
      root.endEdit()
      return
    }
    var title = Tasks.trim(root.editTitle)
    var notes = Tasks.trim(root.editNotes)
    var priority = root.editPriority
    var args = ["edit", task.id]
    var changes = {}
    if (title !== "" && title !== task.title) {
      args.push("--title=" + title)
      changes.title = title
    }
    if (notes !== Tasks.trim(task.description) || priority !== task.priority) {
      args.push("--notes=" + notes, "--priority", priority)
      changes.description = notes
      changes.priority = priority
    }
    if (args.length > 2) {
      var old = { title: task.title, description: task.description, priority: task.priority }
      root.replaceTask(task.id, changes)
      root.setPending(task.id, true)
      root.enqueue(args.concat(root.taskListArgs(task)), function(data) {
        root.setPending(task.id, false)
        if (!data.ok) root.replaceTask(task.id, old)
      })
    }
    root.endEdit()
  }

  function endEdit() {
    if (root.editingId === "") return
    root.editingId = ""
    if (root.opened && !addField.activeFocus && !searchField.activeFocus) keyCatcher.forceActiveFocus()
    if (root.snapshotWanted) root.requestSnapshot(root.snapshotArgs)
  }

  function setTab(tab) {
    tab = Tasks.normalizeTab(tab)
    if (tab === root.activeTab) return
    root.saveEdit()
    root.armedDelete = ""
    root.armedClear = false
    root.activeTab = tab
    root.cursor = -1
    taskList.positionViewAtBeginning()
    tabSaveTimer.restart()
  }

  function switchList(step) {
    if (root.lists.length < 2 || !root.currentList) return
    var idx = 0
    for (var i = 0; i < root.lists.length; i++) if (root.lists[i].id === root.currentList.id) idx = i
    var next = root.lists[(idx + step + root.lists.length) % root.lists.length]
    root.saveEdit()
    root.currentList = next
    root.openTasks = []
    root.completedTasks = []
    root.completedCount = 0
    root.cursor = -1
    root.requestSnapshot(["use", next.id])
  }

  function signIn() {
    root.close()
    root.awaitingAuth = true
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", "python3 '" + root.helperPath + "' auth"])
  }

  function openWeb() {
    root.close()
    Quickshell.execDetached(["xdg-open", "https://tasks.google.com/"])
  }

  function clampCursor() {
    if (root.cursor >= root.rows.length) root.cursor = root.rows.length - 1
  }

  function moveCursor(dy) {
    if (root.rows.length === 0) return
    if (root.cursor < 0) {
      root.cursor = dy > 0 ? 0 : root.rows.length - 1
      return
    }
    root.cursor = Math.max(-1, Math.min(root.rows.length - 1, root.cursor + dy))
  }

  function cursorTask() {
    var row = root.rows[root.cursor]
    return row ? row.task : null
  }

  function focusAdd() {
    // Hidden while signed out or before the first load. Focusing it then
    // would block keyCatcher, and Esc would stop closing the panel.
    if (!addField.visible) return
    root.saveEdit()
    root.cursor = -1
    addField.forceActiveFocus()
  }

  function focusSearch() {
    if (!searchField.visible) return
    root.saveEdit()
    root.cursor = -1
    searchField.forceActiveFocus()
    searchField.selectAll()
  }

  function leaveField() {
    keyCatcher.forceActiveFocus()
  }

  function submitAdd() {
    var title = Tasks.trim(addField.text)
    if (title === "") {
      addField.forceActiveFocus()
      return
    }
    root.addTask(title, addNotes.text, root.draftPriority)
    addField.text = ""
    addNotes.text = ""
    addField.forceActiveFocus()
  }

  // xkb keycodes (evdev + 8) of the US-QWERTY keys the panel binds. On a
  // non-Latin layout (Hebrew: j types "ח") event.text matches none of them,
  // so those keys are read by physical position instead.
  readonly property var qwertyKeys: ({ 38: "a", 54: "c", 26: "e", 43: "h", 31: "i", 44: "j",
    45: "k", 46: "l", 57: "n", 32: "o", 33: "p", 27: "r", 53: "x", 61: "/" })

  function latinKey(event) {
    var t = event.text || ""
    // Any Latin layout (QWERTY, Dvorak, Colemak…) keeps its own letters.
    if (/^[A-Za-z]$/.test(t)) return t
    var k = root.qwertyKeys[event.nativeScanCode]
    if (k === undefined) return t
    return (event.modifiers & Qt.ShiftModifier) ? k.toUpperCase() : k
  }

  // ------------------------------------------------------------- lifecycle

  // Room on the right for the count badge where it overhangs the button.
  implicitWidth: button.implicitWidth + (countBadge.visible
    ? Math.max(0, countBadge.x + countBadge.width - button.implicitWidth) : 0)
  implicitHeight: button.implicitHeight

  Component.onCompleted: root.refresh()

  onOpenedChanged: {
    if (opened) {
      root.cursor = -1
      root.armedDelete = ""
      root.armedClear = false
      root.nowSec = Math.floor(Date.now() / 1000)
      if (root.nowSec - root.fetchedAt > 30) root.refresh()
    } else {
      root.saveEdit()
    }
  }

  IpcHandler {
    target: root.ipcTarget

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    // Open the panel with the cursor in "Add a task".
    function compose(): void { root.compose() }
    function refresh(): void { root.refresh() }
  }

  Process {
    id: snapshotProc
    property var args: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applySnapshot(root.parseResult(text))
    }
  }

  Process {
    id: actionProc
    property var onResult: null
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.finishAction(text)
    }
  }

  // A burst of checkmarks becomes one reconciling snapshot.
  Timer {
    id: settleTimer
    interval: 700
    onTriggered: root.requestSnapshot(root.snapshotWanted ? root.snapshotArgs : root.refreshArgs())
  }

  Timer {
    interval: root.refreshMinutes * 60000
    running: true
    repeat: true
    onTriggered: if (!root.signedOut) root.refresh()
  }

  // Keeps "updated N min ago" current while the panel is open.
  Timer {
    interval: 30000
    running: root.opened
    repeat: true
    onTriggered: root.nowSec = Math.floor(Date.now() / 1000)
  }

  Timer {
    id: actionErrorTimer
    interval: 8000
    onTriggered: root.actionError = ""
  }

  // After "Connect", poll until the sign-in in the terminal lands (5 min cap).
  Timer {
    id: authPoll
    interval: 3000
    repeat: true
    running: root.awaitingAuth
    property int ticks: 0
    onRunningChanged: ticks = 0
    onTriggered: {
      if (++ticks > 100) root.awaitingAuth = false
      else if (!snapshotProc.running) root.refresh()
    }
  }

  Timer {
    id: disarmTimer
    interval: 3000
    onTriggered: {
      root.armedDelete = ""
      root.armedClear = false
    }
  }

  // One-shot timers made by after().
  Component {
    id: delayTimer
    Timer {
      property var callback: null
      onTriggered: {
        callback()
        destroy()
      }
    }
  }

  // The panel grabs focus for its key catcher right after it maps; take the
  // field after that.
  Timer {
    id: composeTimer
    interval: 120
    onTriggered: root.focusAdd()
  }

  // Signing in happens in a terminal; pick the new token up as soon as it lands.
  FileView {
    path: root.tokenPath
    watchChanges: true
    printErrors: false
    onFileChanged: if (root.signedOut) root.refresh()
  }

  // The last tab, so the panel opens where it was left.
  FileView {
    id: panelStateFile
    path: root.stateDir + "/panel.json"
    atomicWrites: true
    printErrors: false
    onLoaded: {
      try {
        var data = JSON.parse(text())
        if (data && data.tab) root.activeTab = Tasks.normalizeTab(data.tab)
      } catch (e) {
      }
    }
  }

  Timer {
    id: tabSaveTimer
    interval: 800
    onTriggered: panelStateDirProc.running = true
  }

  Process {
    id: panelStateDirProc
    command: ["mkdir", "-p", "-m", "700", root.stateDir]
    onExited: panelStateFile.setText(JSON.stringify({ tab: root.activeTab }) + "\n")
  }

  FileView {
    id: themeColorsFile
    path: Quickshell.env("HOME") + "/.local/state/omarchy/current/theme/colors.toml"
    printErrors: false
    onLoaded: root.priorityColors = Tasks.themeColors(text())
  }

  // ------------------------------------------------------------- bar button

  WidgetButton {
    id: button
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    width: implicitWidth
    bar: root.bar
    text: root.iconGlyph
    fontSize: Style.bar.iconFont
    foreground: root.signedOut || (root.errorText !== "" && !root.loadedOnce) ? Commons.Color.muted : root.barForeground
    dimmed: root.loading && !root.loadedOnce
    active: root.ready && root.highestOngoing === "critical"
    activeColor: root.badgeColor
    tooltipText: root.tooltip()
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.refresh()
      else if (buttonCode === Qt.MiddleButton) root.compose()
      else root.toggle()
    }
  }

  // Open count, colored by the highest priority among the open tasks.
  Rectangle {
    id: countBadge
    visible: root.showCount && root.ready && root.openCount > 0
    // Over the icon's top-right corner.
    x: Math.round(button.implicitWidth / 2 + Style.space(3))
    y: Math.max(0, Math.round(button.height / 2 - Style.bar.iconFont / 2 - height / 2 + Style.space(1)))
    z: 10
    width: Math.max(height, badgeLabel.implicitWidth + Style.space(5))
    height: Style.space(12)
    radius: height / 2
    color: root.badgeColor
    border.width: 1
    border.color: Commons.Color.bar.background

    Text {
      id: badgeLabel
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: root.openCount > 99 ? "99+" : String(root.openCount)
      color: Commons.Color.background
      font.family: root.fontFamily
      font.pixelSize: Math.round(Style.font.caption * 0.8)
      font.bold: true
    }
  }

  // Open with the cursor in "Add a task"; close if already open. Bound to
  // SUPER+SHIFT+T and the bar icon's middle click.
  function compose() {
    if (root.opened) {
      root.close()
      return
    }
    root.open()
    composeTimer.restart()
  }

  // ------------------------------------------------------------- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(540))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    // Room the task list may take: what the screen leaves under the bar,
    // at most 760px of panel, minus everything else in it.
    readonly property real maxContentHeight: Math.min(Style.space(760),
      panel.availableCardHeight > 0 ? panel.availableCardHeight - panel.verticalContentInset : Style.space(760))

    LayoutKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: addField.activeFocus || addNotes.activeFocus || searchField.activeFocus || root.editingId !== ""

      onCloseRequested: {
        if (root.armedDelete !== "" || root.armedClear) {
          root.armedDelete = ""
          root.armedClear = false
        } else {
          root.close()
        }
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        if (dx !== 0) root.setTab(Tasks.cycleTab(root.activeTab, dx))
        else root.moveCursor(dy)
      }
      onActivateRequested: {
        var task = root.cursorTask()
        if (task) root.setDone(task, !task.completed)
      }
      onExpandRequested: {
        var task = root.cursorTask()
        if (task) root.toggleExpanded(task.id)
      }
      onDeleteRequested: {
        var task = root.cursorTask()
        if (task) root.deleteTask(task)
      }
      onTextKey: function(t) {
        var task = root.cursorTask()
        if (t === "n" || t === "a" || t === "i" || t === "o") root.focusAdd()
        else if (t === "/") root.focusSearch()
        else if (t === "r" || t === "R") root.refresh()
        else if (t === "H") root.switchList(-1)
        else if (t === "L") root.switchList(1)
        else if (t === "C" && root.activeTab === "complete") root.clearCompleted()
        else if (t === "e" && task) root.startEdit(task)
        else if (t === "p" && task) root.moveTask(task)
        else if (t >= "1" && t <= "4" && task && !task.completed) root.setPriority(task, Tasks.PRIORITIES[Number(t) - 1])
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)

        // ---- header

        Item {
          id: header
          width: parent.width
          height: Math.max(headerText.implicitHeight, headerButtons.implicitHeight)

          Column {
            id: headerText
            anchors.left: parent.left
            anchors.right: headerButtons.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(1)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.tr("appName")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }

            Text {
              width: parent.width
              visible: text !== ""
              textFormat: Text.PlainText
              text: root.headerMeta()
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          Row {
            id: headerButtons
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              visible: root.ready
              anchors.verticalCenter: parent.verticalCenter
              rightPadding: Style.space(6)
              textFormat: Text.PlainText
              text: root.tr("headerHints")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
            PanelActionButton {
              visible: root.lists.length > 1
              iconText: root.prevGlyph
              tooltipText: root.tr("prevList")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.switchList(-1)
            }
            PanelActionButton {
              visible: root.lists.length > 1
              iconText: root.nextGlyph
              tooltipText: root.tr("nextList")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.switchList(1)
            }
            PanelActionButton {
              iconText: root.refreshGlyph
              tooltipText: root.tr("refresh")
              foreground: root.foreground
              fontFamily: root.fontFamily
              enabled: !root.loading
              onClicked: root.refresh()
            }
            PanelActionButton {
              iconText: root.webGlyph
              tooltipText: root.tr("openWeb")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.openWeb()
            }
          }
        }

        // ---- not connected

        Column {
          id: signedOutBlock
          visible: root.signedOut
          width: parent.width
          spacing: Style.space(10)

          Text {
            textFormat: Text.PlainText
            width: parent.width
            wrapMode: Text.WordWrap
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            text: root.errorCode === "setup_required" ? root.tr("setupText")
              : root.errorCode === "auth_expired" ? root.tr("expiredText")
              : root.tr("signInText")
          }

          Button {
            text: root.tr("connect")
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.signIn()
          }
        }

        // ---- error banner (signed in, but the last call failed)

        Text {
          id: errorBanner
          textFormat: Text.PlainText
          visible: text !== "" && !root.signedOut
          width: parent.width
          text: root.actionError !== "" ? root.tr("saveFailed", root.actionError)
            : root.errorText === "" ? ""
            : root.errorCode === "offline" ? root.tr("offline")
            : root.errorText
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
        }

        Text {
          id: expiryNote
          textFormat: Text.PlainText
          visible: root.refreshExpiresAt > 0 && !root.signedOut
          width: parent.width
          text: {
            var days = Math.max(1, Math.round((root.refreshExpiresAt - root.nowSec) / 86400))
            return days === 1 ? root.tr("expiresOne") : root.tr("expiresMany", days)
          }
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        // ---- search

        TextField {
          id: searchField
          objectName: "searchField"
          visible: root.ready
          width: parent.width
          placeholderText: root.tr("searchPlaceholder")
          foreground: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          onTextChanged: {
            root.query = text
            root.cursor = -1
          }
          Keys.onEscapePressed: function(event) {
            if (text !== "") text = ""
            else root.leaveField()
            event.accepted = true
          }
          Keys.onDownPressed: function(event) {
            root.leaveField()
            root.cursor = root.rows.length > 0 ? 0 : -1
            event.accepted = true
          }
          Keys.onReturnPressed: function(event) {
            root.leaveField()
            root.cursor = root.rows.length > 0 ? 0 : -1
            event.accepted = true
          }
          Keys.onTabPressed: function(event) {
            root.leaveField()
            root.switchPanel(1)
            event.accepted = true
          }
        }

        // ---- tabs

        Rectangle {
          id: tabRow
          visible: root.ready
          width: parent.width
          height: Style.space(38)
          radius: Style.cornerRadius
          color: Util.alpha(root.foreground, 0.05)
          border.width: 1
          border.color: Util.alpha(root.foreground, 0.10)

          Row {
            anchors.fill: parent
            anchors.margins: Style.space(3)
            spacing: Style.space(3)

            Repeater {
              model: Tasks.TABS

              TabChip {
                required property string modelData
                width: (tabRow.width - Style.space(3) * 4) / 3
                height: parent.height
                label: root.tabLabel(modelData)
                count: root.tabCount(modelData)
                selected: root.activeTab === modelData
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.setTab(modelData)
              }
            }
          }
        }

        // ---- tasks

        ListView {
          id: taskList
          visible: root.ready && root.rows.length > 0
          width: parent.width
          height: Math.min(contentHeight, listCap)
          // Everything else in the panel, so the list takes what is left.
          readonly property real chrome: {
            var h = 0, n = 0
            var others = [header, signedOutBlock, errorBanner, expiryNote, searchField, tabRow, emptyText, clearRow, composer]
            for (var i = 0; i < others.length; i++) {
              if (!others[i].visible) continue
              h += others[i].height
              n++
            }
            return h + n * column.spacing
          }
          readonly property real listCap: Math.max(Style.space(120), panel.maxContentHeight - chrome)
          spacing: 0
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          interactive: contentHeight > height
          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          model: ScriptModel {
            values: root.rows
            objectProp: "key"
          }
          currentIndex: root.cursor
          onCurrentIndexChanged: if (currentIndex >= 0) Qt.callLater(keepCurrentVisible)
          function keepCurrentVisible() {
            if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
          }

          delegate: TaskRow {
            required property var modelData
            required property int index
            task: modelData.task
            rowIndex: index
          }
        }

        Text {
          id: emptyText
          visible: root.ready && root.rows.length === 0
          width: parent.width
          topPadding: Style.space(10)
          bottomPadding: Style.space(10)
          textFormat: Text.PlainText
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
          text: root.emptyText()
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.italic: true
        }

        Item {
          id: clearRow
          visible: root.ready && root.activeTab === "complete" && root.completedCount > 0 && root.query === ""
          width: parent.width
          height: clearButton.implicitHeight

          Button {
            id: clearButton
            anchors.right: parent.right
            text: root.armedClear ? root.tr("clearConfirm", root.completedCount) : root.tr("clearCompleted")
            tooltipText: root.tr("clearTooltip")
            foreground: root.armedClear ? root.urgent : root.foreground
            fontFamily: root.fontFamily
            bordered: true
            onClicked: root.clearCompleted()
          }
        }

        // ---- add

        Rectangle {
          id: composer
          visible: root.ready
          width: parent.width
          height: composerColumn.implicitHeight + Style.space(20)
          radius: Style.cornerRadius
          color: Util.alpha(root.foreground, 0.04)
          border.width: 1
          border.color: Util.alpha(root.foreground, 0.10)

          readonly property bool expanded: addField.activeFocus || addNotes.activeFocus
            || Tasks.trim(addField.text) !== "" || Tasks.trim(addNotes.text) !== ""

          Column {
            id: composerColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(10)
            spacing: Style.space(8)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.tr("newIn", root.tabLabel(root.addTab)).toUpperCase()
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 0.6
            }

            TextField {
              id: addField
              objectName: "addField"
              width: parent.width
              placeholderText: root.addTab === "backlog" ? root.tr("addPlaceholderBacklog") : root.tr("addPlaceholder")
              foreground: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              onAccepted: root.submitAdd()
              onActiveFocusChanged: if (activeFocus) root.cursor = -1
              Keys.onEscapePressed: function(event) {
                if (text !== "" || addNotes.text !== "") {
                  text = ""
                  addNotes.text = ""
                } else {
                  root.leaveField()
                }
                event.accepted = true
              }
              Keys.onUpPressed: function(event) {
                root.leaveField()
                root.cursor = root.rows.length - 1
                event.accepted = true
              }
              Keys.onTabPressed: function(event) {
                addNotes.forceActiveFocus()
                event.accepted = true
              }
            }

            NotesArea {
              id: addNotes
              visible: composer.expanded
              width: parent.width
              foreground: root.foreground
              font.family: root.fontFamily
              placeholderText: root.tr("descPlaceholder")
              onSubmitted: root.submitAdd()
              onEscapePressed: root.leaveField()
              onTabPressed: addField.forceActiveFocus()
            }

            Item {
              visible: composer.expanded
              width: parent.width
              height: Math.max(addChips.implicitHeight, addButton.implicitHeight)

              Flow {
                id: addChips
                anchors.left: parent.left
                anchors.right: addButton.left
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)

                Repeater {
                  model: Tasks.PRIORITIES

                  PriorityChip {
                    required property string modelData
                    label: root.priorityLabel(modelData)
                    accent: root.priorityColor(modelData)
                    selected: root.draftPriority === modelData
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.draftPriority = modelData
                  }
                }
              }

              Button {
                id: addButton
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.tr("add")
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: true
                enabled: Tasks.trim(addField.text) !== ""
                onClicked: root.submitAdd()
              }
            }
          }
        }
      }
    }
  }

  // ------------------------------------------------------------- rows

  component TaskRow: Item {
    id: row
    required property var task
    required property int rowIndex

    readonly property bool pending: !!root.pendingIds[task.id]
    readonly property bool armed: root.armedDelete === task.id
    readonly property bool editing: root.editingId === task.id
    readonly property bool temporary: task.id.indexOf("pending-") === 0
    readonly property bool expanded: !!root.expandedIds[task.id] && !editing
    readonly property bool hasCursor: root.cursor === rowIndex && leaveKind === ""
    readonly property bool parked: root.inBacklog(task)
    // "done" | "undo" | "delete" | "move" while the row animates out, else "".
    readonly property string leaveKind: root.leaving[task.id] || ""
    // Checking off flips the circle at once; the task moves tabs after the fade.
    readonly property bool looksDone: row.leaveKind === "done" ? true : row.leaveKind === "undo" ? false : task.completed
    readonly property string priority: Tasks.normalizePriority(editing ? root.editPriority : task.priority)
    readonly property color accent: root.priorityColor(row.priority)
    readonly property var due: root.dueInfo(task)
    readonly property string description: Tasks.trim(task.description)
    // Subtasks indent under their parent, but not in search results.
    readonly property real indent: root.query === "" ? Math.min(3, task.depth || 0) * Style.space(18) : 0
    readonly property bool chromeVisible: (row.hasCursor || rowHover.hovered || row.expanded || row.editing || row.armed)
      && !row.temporary && row.leaveKind === ""
    // The first line: pill, title and buttons are centered on it.
    readonly property real band: Style.space(24)
    readonly property real pad: Style.space(9)

    // Exit animation: collapse 1 -> 0 folds the row away, slide pushes it
    // toward the trash button.
    property real collapse: 1
    property real slide: 0

    width: ListView.view ? ListView.view.width : 0
    height: (card.height + Style.space(6)) * row.collapse
    clip: true
    transform: Translate { x: row.slide }

    states: [
      State {
        name: "checked"
        when: row.leaveKind === "done" || row.leaveKind === "undo"
        PropertyChanges { target: row; collapse: 0; opacity: 0 }
      },
      State {
        name: "moved"
        when: row.leaveKind === "move"
        PropertyChanges { target: row; collapse: 0; opacity: 0 }
      },
      State {
        name: "deleted"
        when: row.leaveKind === "delete"
        PropertyChanges { target: row; collapse: 0; opacity: 0; slide: Style.space(40) }
      }
    ]

    // Each finishes before doneAnimMs / moveAnimMs / deleteAnimMs commits it.
    transitions: [
      Transition {
        to: "checked"
        SequentialAnimation {
          NumberAnimation { target: check; property: "scale"; to: 1.25; duration: Style.duration(90); easing.type: Easing.OutCubic }
          NumberAnimation { target: check; property: "scale"; to: 1; duration: Style.duration(130); easing.type: Easing.OutCubic }
          PauseAnimation { duration: Style.duration(140) }
          NumberAnimation { properties: "collapse,opacity"; duration: Style.duration(220); easing.type: Easing.OutCubic }
        }
      },
      Transition {
        to: "moved"
        NumberAnimation { properties: "collapse,opacity"; duration: Style.duration(240); easing.type: Easing.OutCubic }
      },
      Transition {
        to: "deleted"
        SequentialAnimation {
          NumberAnimation { properties: "slide,opacity"; duration: Style.duration(170); easing.type: Easing.OutCubic }
          NumberAnimation { properties: "collapse"; duration: Style.duration(150); easing.type: Easing.OutCubic }
        }
      }
    ]

    HoverHandler {
      id: rowHover
      onHoveredChanged: if (hovered) root.cursor = row.rowIndex
    }

    Rectangle {
      id: card
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: row.indent
      anchors.top: parent.top
      height: Math.max(row.band, body.implicitHeight) + row.pad * 2
      radius: Style.cornerRadius
      color: Util.alpha(root.foreground, row.hasCursor ? 0.085 : row.looksDone ? 0.03 : 0.045)
      border.width: 1
      border.color: row.editing ? Util.alpha(Commons.Color.accent, 0.6)
        : Util.alpha(root.foreground, row.hasCursor ? 0.22 : 0.10)
      Behavior on color { ColorAnimation { duration: Style.duration(90) } }

      // A click on the card shows or hides the description; while another
      // row is being edited it saves that edit first.
      MouseArea {
        anchors.fill: parent
        enabled: !row.editing
        cursorShape: Qt.PointingHandCursor
        onClicked: {
          if (root.editingId !== "") root.saveEdit()
          else root.toggleExpanded(row.task.id)
        }
      }

      // ---- check circle

      Item {
        id: check
        anchors.left: parent.left
        anchors.leftMargin: Style.space(12)
        y: row.pad + (row.band - height) / 2
        width: Style.space(20)
        height: width
        opacity: row.pending && row.leaveKind === "" ? 0.45 : 1.0

        Rectangle {
          anchors.fill: parent
          radius: width / 2
          color: row.looksDone ? row.accent : checkHover.hovered ? Util.alpha(row.accent, 0.2) : "transparent"
          border.width: 2
          border.color: row.accent

          Text {
            visible: row.looksDone
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: root.checkGlyph
            color: Commons.Color.background
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        HoverHandler {
          id: checkHover
          cursorShape: Qt.PointingHandCursor
        }

        TapHandler {
          onTapped: root.setDone(row.task, !row.task.completed)
        }
      }

      // ---- buttons

      Row {
        id: actions
        anchors.right: parent.right
        anchors.rightMargin: Style.space(6)
        y: row.pad + (row.band - height) / 2
        spacing: Style.space(1)
        z: 2
        opacity: row.chromeVisible ? 1 : 0
        enabled: row.chromeVisible
        Behavior on opacity { NumberAnimation { duration: Style.duration(90) } }

        PanelActionButton {
          visible: !row.editing
          iconText: row.expanded ? root.collapseGlyph : root.expandGlyph
          tooltipText: row.expanded ? root.tr("collapse") : root.tr("expand")
          foreground: root.dim
          hoverColor: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.toggleExpanded(row.task.id)
        }
        PanelActionButton {
          visible: !row.task.completed && !row.editing
          iconText: row.parked ? root.startGlyph : root.parkGlyph
          tooltipText: row.parked ? root.tr("start") : root.tr("park")
          foreground: root.dim
          hoverColor: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.moveTask(row.task)
        }
        PanelActionButton {
          iconText: root.editGlyph
          tooltipText: row.editing ? root.tr("saveEdit") : root.tr("edit")
          foreground: row.editing ? Commons.Color.accent : root.dim
          hoverColor: row.editing ? Commons.Color.accent : root.foreground
          fontFamily: root.fontFamily
          onClicked: row.editing ? root.saveEdit() : root.startEdit(row.task)
        }
        PanelActionButton {
          visible: !row.editing
          iconText: root.trashGlyph
          tooltipText: row.armed ? root.tr("deleteConfirm") : root.tr("delete")
          foreground: row.armed ? root.urgent : root.dim
          hoverColor: root.urgent
          fontFamily: root.fontFamily
          onClicked: root.deleteTask(row.task)
        }
      }

      // ---- text

      Column {
        id: body
        anchors.left: check.right
        anchors.leftMargin: Style.space(10)
        anchors.right: row.editing ? actions.left : parent.right
        anchors.rightMargin: row.editing ? Style.space(6) : Style.space(10) + (row.chromeVisible ? actions.width : 0)
        y: row.pad
        spacing: Style.space(4)

        Item {
          id: titleLine
          visible: !row.editing
          width: parent.width
          height: Math.max(row.band, titleText.y + titleText.height)

          Rectangle {
            id: pill
            anchors.left: parent.left
            y: (row.band - height) / 2
            width: pillLabel.implicitWidth + Style.space(10)
            height: pillLabel.implicitHeight + Style.space(4)
            radius: height / 2
            color: Util.alpha(row.accent, 0.2)
            border.width: 1
            border.color: Util.alpha(row.accent, 0.55)

            Text {
              id: pillLabel
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: root.priorityLabel(row.priority).toUpperCase()
              color: row.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 0.6
            }
          }

          Text {
            id: titleText
            anchors.left: pill.right
            anchors.leftMargin: Style.space(8)
            anchors.right: parent.right
            y: Math.round((row.band - implicitHeight / Math.max(1, lineCount)) / 2)
            textFormat: Text.PlainText
            text: row.task.title
            color: row.looksDone ? root.dim : root.foreground
            opacity: row.pending && row.leaveKind === "" ? 0.6 : 1.0
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: !row.looksDone
            font.strikeout: row.looksDone
            wrapMode: Text.Wrap
            maximumLineCount: row.expanded ? 12 : 2
            elide: Text.ElideRight
          }
        }

        // Due date, and the description's first line while collapsed.
        Text {
          visible: !row.editing && text !== ""
          width: parent.width
          textFormat: Text.PlainText
          text: {
            var bits = []
            if (row.due) bits.push(row.due.label)
            if (!row.expanded && row.description !== "") bits.push(Tasks.firstLine(row.description))
            return bits.join(" · ")
          }
          color: row.due && row.due.overdue ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }

        Text {
          visible: row.expanded
          width: parent.width
          textFormat: Text.PlainText
          text: row.description !== "" ? row.description : root.tr("noDescription")
          color: row.description !== "" ? Qt.darker(root.foreground, 1.3) : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.italic: row.description === ""
          wrapMode: Text.Wrap
        }

        Loader {
          active: row.editing
          visible: active
          width: parent.width
          sourceComponent: Column {
            spacing: Style.space(8)

            TextField {
              id: editTitleField
              width: parent.width
              foreground: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              Component.onCompleted: {
                text = root.editTitle
                selectAll()
                forceActiveFocus()
              }
              onTextChanged: root.editTitle = text
              onAccepted: root.saveEdit()
              Keys.onEscapePressed: function(event) {
                root.endEdit()
                event.accepted = true
              }
              Keys.onTabPressed: function(event) {
                editNotesField.forceActiveFocus()
                event.accepted = true
              }
            }

            NotesArea {
              id: editNotesField
              width: parent.width
              foreground: root.foreground
              font.family: root.fontFamily
              placeholderText: root.tr("descPlaceholder")
              Component.onCompleted: text = root.editNotes
              onTextChanged: root.editNotes = text
              onSubmitted: root.saveEdit()
              onEscapePressed: root.endEdit()
              onTabPressed: editTitleField.forceActiveFocus()
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: Tasks.PRIORITIES

                PriorityChip {
                  required property string modelData
                  label: root.priorityLabel(modelData)
                  accent: root.priorityColor(modelData)
                  selected: root.editPriority === modelData
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.editPriority = modelData
                }
              }

              Text {
                height: Style.space(26)
                leftPadding: Style.space(6)
                verticalAlignment: Text.AlignVCenter
                textFormat: Text.PlainText
                text: root.tr("editHint")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }
        }
      }
    }
  }

  // PanelKeyCatcher (qs.Ui) with the same signals, except letters go through
  // latinKey() and Enter (expand) is told apart from Space (check off).
  // PanelKeyCatcher matches event.text, so on the Hebrew layout j arrives as
  // "ח" and none of the panel's letter keys did anything.
  component LayoutKeyCatcher: Item {
    id: catcher

    property bool blocked: false

    signal moveRequested(int dx, int dy)
    signal activateRequested()
    signal expandRequested()
    signal closeRequested()
    signal deleteRequested()
    signal tabRequested(int direction)
    signal textKey(string text)

    focus: true
    Keys.priority: Keys.BeforeItem
    Keys.onPressed: function(event) {
      if (catcher.blocked) return
      var t = root.latinKey(event)

      if (event.key === Qt.Key_Escape) {
        catcher.closeRequested(); event.accepted = true; return
      }
      if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
        catcher.tabRequested((event.modifiers & Qt.ShiftModifier) || event.key === Qt.Key_Backtab ? -1 : 1)
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Down || t === "j") {
        catcher.moveRequested(0, 1); event.accepted = true; return
      }
      if (event.key === Qt.Key_Up || t === "k") {
        catcher.moveRequested(0, -1); event.accepted = true; return
      }
      if (event.key === Qt.Key_Right || t === "l") {
        catcher.moveRequested(1, 0); event.accepted = true; return
      }
      if (event.key === Qt.Key_Left || t === "h") {
        catcher.moveRequested(-1, 0); event.accepted = true; return
      }
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        catcher.expandRequested(); event.accepted = true; return
      }
      if (event.key === Qt.Key_Space) {
        catcher.activateRequested(); event.accepted = true; return
      }
      if (t === "x" || t === "X") {
        catcher.deleteRequested(); event.accepted = true; return
      }
      if (t.length === 1) {
        catcher.textKey(t)
        event.accepted = true
      }
    }
  }
}
