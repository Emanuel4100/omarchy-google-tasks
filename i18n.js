.pragma library

// UI strings for the Google Tasks widget. tr() fills {0}, {1}, …

var strings = {
  en: {
    appName: "Google Tasks",
    tooltipSetup: "Google Tasks: not set up. Click for steps",
    tooltipSignedOut: "Google Tasks: not signed in",
    tooltipExpired: "Google Tasks: Google ended the sign-in",
    tooltipLoading: "Google Tasks: loading…",
    tooltipCount: "Google Tasks: {0} open in {1}",
    tooltipOpen: "Google Tasks: {0} open",
    tooltipFailed: " (last update failed)",
    justNow: "just now",
    minAgo: "{0} min ago",
    hoursAgo: "{0} h ago",
    notConnected: "Not connected",
    loading: "Loading…",
    syncing: "syncing…",
    updated: "updated {0}",
    today: "Today",
    tomorrow: "Tomorrow",
    yesterday: "Yesterday",
    noResult: "gtasks returned no result. Run it in a terminal to see why.",
    unknownError: "Unknown error",
    noConnection: "no connection",
    prevList: "Previous list (Shift+H)",
    nextList: "Next list (Shift+L)",
    refresh: "Refresh (r)",
    openWeb: "Open Google Tasks in the browser",
    setupText: "One-time setup: in Google Cloud Console, enable the Google Tasks API, create an OAuth client of type \"Desktop app\", and save its JSON as ~/.config/gtasks/client_secret.json. Then connect below.",
    expiredText: "Google ended the sign-in. If this happens about every 7 days, the OAuth app is still in Testing: publish it (Google Auth Platform > Audience > Publish app), then reconnect.",
    signInText: "Sign in to your Google account to load your tasks.",
    connect: "Connect Google account",
    saveFailed: "Couldn't save that change: {0}",
    offline: "Offline. Showing the last tasks fetched.",
    expiresOne: "Sign-in expires in 1 day. Publish the OAuth app (Google Auth Platform > Audience) to stop this.",
    expiresMany: "Sign-in expires in {0} days. Publish the OAuth app (Google Auth Platform > Audience) to stop this.",
    headerHints: "n new · / search",
    tabBacklog: "Backlog",
    tabOngoing: "Ongoing",
    tabCompleted: "Completed",
    priorityCritical: "Critical",
    priorityHigh: "High",
    priorityMedium: "Medium",
    priorityLow: "Low",
    searchPlaceholder: "Search tasks (/)",
    newIn: "New · {0}",
    addPlaceholder: "Add a task (n)",
    addPlaceholderBacklog: "Add to the backlog (n)",
    descPlaceholder: "Description · Shift+Enter for a new line",
    add: "Add",
    noMatch: "No tasks match \u201c{0}\u201d",
    emptyBacklog: "Nothing in the backlog",
    emptyOngoing: "Nothing ongoing. Nice.",
    emptyCompleted: "Nothing completed yet",
    noDescription: "No description",
    expand: "Show description (Enter)",
    collapse: "Hide description (Enter)",
    park: "Move to the backlog (p)",
    start: "Move to ongoing (p)",
    edit: "Edit (e)",
    saveEdit: "Save (Enter)",
    editHint: "Enter saves · Esc cancels",
    delete: "Delete (x)",
    deleteConfirm: "Click again to delete",
    clearCompleted: "Clear completed",
    clearConfirm: "Delete {0} for good?",
    clearTooltip: "Delete every completed task from Google Tasks (Shift+C)"
  }
}

function tr(key, args) {
  var text = strings.en[key]
  if (text === undefined) return key
  args = args || []
  return text.replace(/\{(\d+)\}/g, function(match, i) {
    return i < args.length ? String(args[i]) : match
  })
}
