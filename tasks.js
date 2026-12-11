.pragma library

// Task helpers for the Google Tasks widget: priorities, tabs, sorting and
// search. Pure functions over the plain task objects the `gtasks` CLI
// returns ({id, list, title, description, priority, due, completed,
// completedAt, depth, …}); they return new arrays so QML bindings update.

var PRIORITIES = ["critical", "high", "medium", "low"]
var RANK = { critical: 0, high: 1, medium: 2, low: 3 }
var DEFAULT_PRIORITY = "medium"
var TABS = ["backlog", "ongoing", "complete"]

// Used when the theme's colors.toml has no red/orange/yellow/blue.
var FALLBACK_COLORS = { critical: "#E24B4A", high: "#E8892D", medium: "#D4B43C", low: "#3D8FD9" }

function trim(value) {
  return String(value || "").replace(/^\s+|\s+$/g, "")
}

function normalizePriority(value) {
  var p = String(value || "").toLowerCase()
  return RANK.hasOwnProperty(p) ? p : DEFAULT_PRIORITY
}

function rank(priority) {
  return RANK[normalizePriority(priority)]
}

function normalizeTab(tab) {
  return TABS.indexOf(String(tab)) >= 0 ? String(tab) : "ongoing"
}

function cycleTab(current, direction) {
  var i = TABS.indexOf(current)
  if (i < 0) i = 1
  return TABS[(i + (direction > 0 ? 1 : -1) + TABS.length) % TABS.length]
}

// Priority colors from the theme's colors.toml (red, orange, yellow, blue),
// so they change with the theme.
function themeColors(raw) {
  var named = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(/^\s*([A-Za-z0-9_]+)\s*=\s*["'](#[0-9A-Fa-f]{6})(?:[0-9A-Fa-f]{2})?["']/)
    if (m) named[m[1]] = m[2]
  }
  return {
    critical: named.red || named.color1 || FALLBACK_COLORS.critical,
    high: named.orange || FALLBACK_COLORS.high,
    medium: named.yellow || named.color3 || FALLBACK_COLORS.medium,
    low: named.blue || named.color4 || FALLBACK_COLORS.low
  }
}

// Open tasks by priority, Google's order within a priority. A subtask
// stays right under its parent and moves with it.
function sortOpen(tasks) {
  var groups = []
  for (var i = 0; i < tasks.length; i++) {
    var t = tasks[i]
    if ((t.depth || 0) > 0 && groups.length > 0) groups[groups.length - 1].items.push(t)
    else groups.push({ head: t, index: groups.length, items: [t] })
  }
  groups.sort(function(a, b) {
    return (rank(a.head.priority) - rank(b.head.priority)) || (a.index - b.index)
  })
  var out = []
  for (var g = 0; g < groups.length; g++)
    for (var j = 0; j < groups[g].items.length; j++) out.push(groups[g].items[j])
  return out
}

// Most recently completed first. completedAt is an ISO time, so text order
// is time order.
function sortDone(tasks) {
  return tasks.slice().sort(function(a, b) {
    var x = String(a.completedAt || ""), y = String(b.completedAt || "")
    return x < y ? 1 : x > y ? -1 : 0
  })
}

// `labels` maps a priority to its (translated) name, so "high" finds the
// High tasks in any language.
function filter(tasks, query, labels) {
  var needle = trim(query).toLowerCase()
  if (needle === "") return tasks
  return tasks.filter(function(t) {
    return String(t.title || "").toLowerCase().indexOf(needle) >= 0
      || String(t.description || "").toLowerCase().indexOf(needle) >= 0
      || String((labels && labels[normalizePriority(t.priority)]) || "").toLowerCase().indexOf(needle) >= 0
  })
}

// The most urgent priority among the tasks, or "" when there are none.
function highest(tasks) {
  var best = ""
  for (var i = 0; i < tasks.length; i++) {
    var p = normalizePriority(tasks[i].priority)
    if (best === "" || RANK[p] < RANK[best]) best = p
  }
  return best
}

function firstLine(text) {
  var s = trim(text)
  var nl = s.indexOf("\n")
  return nl >= 0 ? s.slice(0, nl) : s
}

function findIndex(tasks, id) {
  for (var i = 0; i < tasks.length; i++) if (tasks[i].id === id) return i
  return -1
}

function without(tasks, id) {
  return tasks.filter(function(t) { return t.id !== id })
}

function patched(tasks, id, changes) {
  return tasks.map(function(t) { return t.id === id ? Object.assign({}, t, changes) : t })
}
