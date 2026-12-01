import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "jimjonesbr.checkmk"
  manageIpc: false

  property var anchorItem: null
  // The BarWidget that owns the data. The bar identifies popouts by that widget.
  property var hostWidget: null

  // "hosts", "problems", "host" (the services of currentHost), "servers", "edit", "unlock" or "about"
  property string view: "hosts"
  property string mainView: "hosts"
  property string currentServer: ""
  property string currentHost: ""
  property bool showAll: false
  // Only services in this state, -1 for all. Set by clicking a count or with "f".
  property int stateFilter: -1
  property int cursor: 0
  // Expanded service row, shows full output and metrics
  property string expanded: ""

  readonly property var status: hostWidget ? hostWidget.status : null
  readonly property var services: status ? status.services : []
  readonly property var hosts: status ? status.hosts : []
  readonly property var polledServers: status ? status.servers : []
  readonly property bool multiServer: polledServers.length > 1
  readonly property var hostInfo: Model.findHost(hosts, currentServer, currentHost)
  readonly property bool unconfigured: !!status && status.unconfigured === true
  readonly property bool settingsView: view === "servers" || view === "edit" || view === "unlock" || view === "about"
  // The view the about page goes back to
  property string aboutReturn: "hosts"
  readonly property var lockedServers: polledServers.filter(function(s) { return s.locked })
  // Each list has its own rows, so a list never sees another one's rows while the view changes
  readonly property var serverRowsList: view === "servers" ? Model.serverRows(configured, polledServers) : []
  readonly property var hostRowsList: view === "hosts" ? hosts : []
  readonly property var serviceRowsList: view === "host"
    ? Model.byState(Model.hostServices(services, currentServer, currentHost), stateFilter)
    : view === "problems"
      ? Model.groupByHost(Model.byState(showAll || stateFilter >= 0 ? services : Model.problems(services, true), stateFilter))
      : []
  // The counts on top: of the open host, otherwise of all servers
  readonly property var stateCounts: {
    var c = view === "host" ? (hostInfo ? hostInfo.counts : null) : (status ? status.counts : null)
    c = c || {}
    return [{ state: 2, count: c.crit || 0 }, { state: 3, count: c.unknown || 0 },
            { state: 1, count: c.warn || 0 }, { state: 0, count: c.ok || 0 }]
  }
  readonly property var rows: view === "servers" ? serverRowsList : view === "hosts" ? hostRowsList : serviceRowsList
  readonly property int now: hostWidget ? hostWidget.now : 0
  readonly property color fg: bar ? bar.foreground : Color.foreground
  readonly property color dim: Qt.darker(fg, 1.4)
  // Errors share the CRIT colour, which does not follow the theme (see Model.js)
  readonly property color urgent: Model.CRIT_COLOR
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  function colorFor(state) { return Model.stateColor(state, fg) }
  // In the host and server lists OK is green, like in Checkmk
  function hostColorFor(state) { return Model.stateColor(state, fg, Model.OK_COLOR) }

  function open() {
    cursor = 0
    root.controller.show()
    if (unconfigured) showEdit("")
    // Every server waits for its secret: ask right away
    else if (status && !status.reachable && lockedServers.length > 0) showUnlock(lockedServers[0].id)
    else if (hostWidget) hostWidget.refresh()
  }

  // "hosts", "problems", "servers", "host:NAME", "host:SERVER/NAME" or
  // "service:SERVER/HOST/SERVICE[@RANGE]", which opens the host with that service
  // expanded and, with a range like 4h, its graph
  function show(name) {
    name = String(name || "")
    // A click on a notification names a token only: its command line is
    // readable by every local user. checkmk-notify keeps what it stands for.
    if (name.indexOf("note:") === 0) name = noteTarget(name.slice(5))
    // Open first: opening may ask for a password, and the view asked for here
    // comes after that. Without any server, the form to add one stays.
    if (!opened) open()
    if (unconfigured) return
    if (name.indexOf("service:") === 0) {
      // An optional "@4h" etc. also loads the graph of that range
      var range = name.indexOf("@") > 0 ? name.slice(name.lastIndexOf("@") + 1) : ""
      if (range) name = name.slice(0, name.lastIndexOf("@"))
      var parts = name.slice(8).split("/")
      var svc = { server: parts[0], host: parts[1], service: parts.slice(2).join("/") }
      openHost(svc.server, svc.host)
      expanded = rowKey(svc)
      // After the rows of the host view are in place
      Qt.callLater(function() {
        selectWhere(function(r) { return rowKey(r) === rowKey(svc) })
        var row = rows[cursor]
        if (range && row && rowKey(row) === rowKey(svc)) showGraph(row, range, true)
      })
    } else if (name.indexOf("host:") === 0) {
      var target = name.slice(5)
      var slash = target.indexOf("/")
      var info = slash > 0 ? Model.findHost(hosts, target.slice(0, slash), target.slice(slash + 1))
        : Model.findHost(hosts, "", target)
      if (info) openHost(info.server, info.host)
    } else if (name === "hosts" || name === "problems") {
      setView(name)
    } else if (name === "servers") {
      showServers()
    } else if (name === "about") {
      showAbout()
    } else if (name === "unlock" && lockedServers.length > 0) {
      showUnlock(lockedServers[0].id)
    }
  }

  function switchPanel(direction) {
    if (bar && typeof bar.switchPanelFrom === "function") return bar.switchPanelFrom(hostWidget || root, direction)
    return false
  }

  function setView(name) {
    if (view === name) return
    // A password typed but not saved is not kept once its form is left, by
    // Cancel, Esc or any other view
    if (view === "edit") secretField.text = ""
    if (view === "unlock") unlockField.text = ""
    if (name === "hosts" || name === "problems") mainView = name
    view = name
    stateFilter = -1
    cursor = 0
    expanded = ""
    confirmDelete = ""
    scroll.contentY = 0
    if (name !== "edit" && name !== "unlock") keyCatcher.forceActiveFocus()
  }

  function openHost(server, host) {
    currentServer = server
    currentHost = host
    setView("host")
  }

  // Show only the services in this state, or all again when it is already the filter.
  // Outside a host the problems list does the filtering.
  function filterState(state) {
    if (view !== "host" && view !== "problems") setView("problems")
    stateFilter = stateFilter === state ? -1 : state
    cursor = 0
    expanded = ""
    scroll.contentY = 0
  }

  // "f": the next state that has services, CRIT, UNKNOWN, WARN, OK, then all again
  function cycleFilter() {
    var states = stateCounts.filter(function(e) { return e.count > 0 }).map(function(e) { return e.state })
    var next = states.indexOf(stateFilter) + 1
    if (stateFilter >= 0 && next >= states.length) filterState(stateFilter)
    else if (states.length) filterState(states[stateFilter < 0 ? 0 : next])
  }

  function selectWhere(test) {
    for (var i = 0; i < rows.length; i++) if (test(rows[i])) { cursor = i; break }
    Qt.callLater(ensureVisible)
  }

  // One level up: host -> hosts, servers -> hosts or problems, edit -> servers
  function back() {
    if (view === "host") {
      // Back to the list the host was opened from, hosts or problems
      var server = currentServer, host = currentHost
      setView(mainView)
      selectWhere(function(r) { return r.server === server && r.host === host })
    } else if (view === "servers") {
      setView(mainView)
    } else if (view === "unlock") {
      setView(unlockReturn)
    } else if (view === "about") {
      setView(aboutReturn)
    } else if (view === "edit") {
      if (unconfigured) return
      var id = editId
      showServers()
      selectWhere(function(r) { return r.id === id })
    }
  }

  function rowKey(row) { return row.server + "\u0000" + row.host + "\u0000" + row.service }

  function repeaterForView() {
    if (view === "hosts") return hostRepeater
    if (view === "servers") return serverRepeater
    return serviceRepeater
  }

  function moveCursor(dy) {
    if (rows.length === 0) return
    cursor = Math.max(0, Math.min(rows.length - 1, cursor + dy))
    confirmDelete = ""
    // Moving the cursor collapses the expanded service, unless it is the one selected
    if (expanded !== "" && expanded !== rowKey(rows[cursor])) expanded = ""
    ensureVisible()
  }

  function ensureVisible() {
    var item = repeaterForView().itemAt(cursor)
    if (!item) return
    var y = item.mapToItem(column, 0, 0).y
    if (y < scroll.contentY) scroll.contentY = y
    else if (y + item.height > scroll.contentY + scroll.height) scroll.contentY = y + item.height - scroll.height
  }

  function moveSideways(dx) {
    if (dx < 0) {
      if (view === "hosts" || view === "problems") setView("hosts")
      else back()
    } else if (view === "hosts" || view === "servers") {
      activate(cursor)
    }
  }

  // Enter: open a host or server, expand a service, or open an expanded service in Checkmk
  function activate(index) {
    var row = rows[index]
    if (!row) return
    if (view === "hosts") {
      openHost(row.server, row.host)
    } else if (view === "servers") {
      showEdit(row.id)
    } else if (expanded === rowKey(row)) {
      openInCheckmk(row.link)
    } else {
      expanded = rowKey(row)
      Qt.callLater(ensureVisible)
    }
  }

  function openInCheckmk(url) {
    if (!hostWidget) return
    hostWidget.openWebUi(url)
    close()
  }

  onRowsChanged: {
    cursor = Math.min(cursor, Math.max(0, rows.length - 1))
    // The host disappeared, e.g. after removing it or its server
    if (view === "host" && status && !hostInfo) setView("hosts")
  }

  // ---- History graphs, fetched only when a range is picked
  readonly property var graphRanges: [
    { id: "4h", seconds: 4 * 3600 },
    { id: "25h", seconds: 25 * 3600 },
    { id: "1w", seconds: 7 * 86400 },
    { id: "1m", seconds: 31 * 86400 }
  ]
  // The graph of the expanded service: {key, range, loading, error, data}
  property var graph: ({ key: "", range: "" })
  // key + range -> {data, at}, so collapsing and reopening a row fetches nothing
  property var graphCache: ({})
  readonly property int graphCacheSeconds: 300

  // Picking the shown range again hides the graph, unless keep is set
  function showGraph(row, range, keep) {
    // A stale service is the last known state of a server that did not answer:
    // its history is not asked for
    if (!row || row.stale) return
    var key = rowKey(row)
    if (graph.key === key && graph.range === range && (graph.loading || keep)) return
    if (graph.key === key && graph.range === range) {
      graph = { key: "", range: "" }
      return
    }
    var cached = graphCache[key + "\u0000" + range]
    if (cached && Date.now() / 1000 - cached.at < graphCacheSeconds) {
      graph = { key: key, range: range, loading: false, error: "", data: cached.data }
      return
    }
    if (!hostWidget || row.metrics.length === 0) return
    var seconds = 0
    for (var i = 0; i < graphRanges.length; i++) if (graphRanges[i].id === range) seconds = graphRanges[i].seconds
    graph = { key: key, range: range, loading: true, error: "", data: null }
    graphProc.running = false
    graphProc.command = [hostWidget.graphTool]
    graphProc.input = JSON.stringify({ server: row.server, host: row.host, service: row.service, link: row.link,
      seconds: seconds, metrics: row.metrics.map(function(m) { return m.name }) })
    graphProc.running = true
  }

  readonly property int graphCacheSize: 20

  // Stores a graph and drops what is no longer needed: entries past their five
  // minutes, then the oldest ones beyond graphCacheSize
  function cacheGraph(key, data) {
    var now = Date.now() / 1000
    var cache = {}
    var keys = Object.keys(graphCache)
      .filter(function(k) { return now - graphCache[k].at < graphCacheSeconds })
      .sort(function(a, b) { return graphCache[b].at - graphCache[a].at })
      .slice(0, graphCacheSize - 1)
    keys.forEach(function(k) { cache[k] = graphCache[k] })
    cache[key] = { data: data, at: now }
    graphCache = cache
  }

  // g: no graph -> 4h -> 25h -> 1w -> 1m -> no graph
  function cycleGraph() {
    var row = rows[cursor]
    if (!row || row.stale || view === "hosts" || settingsView || !row.metrics || row.metrics.length === 0) return
    var key = rowKey(row)
    expanded = key
    var index = graph.key === key ? graphRanges.map(function(r) { return r.id }).indexOf(graph.range) : -1
    if (index === graphRanges.length - 1) graph = { key: "", range: "" }
    else showGraph(row, graphRanges[index + 1].id)
    Qt.callLater(ensureVisible)
  }

  Process {
    id: graphProc
    // Host and service names go over stdin: on the command line every local
    // user could read them
    property string input: ""
    stdinEnabled: true
    onStarted: {
      write(input + "\n")
      input = ""
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var result = null
        try { result = JSON.parse(text) } catch (e) {}
        var current = root.graph
        if (!current.loading) return
        if (!result || !result.ok) {
          root.graph = { key: current.key, range: current.range, loading: false,
            error: result ? result.error : "Could not load the history", data: null }
          return
        }
        root.cacheGraph(current.key + "\u0000" + current.range, result)
        root.graph = { key: current.key, range: current.range, loading: false, error: "", data: result }
      }
    }
  }

  // ---- Servers. The helper keeps the secrets in the desktop keyring.
  property var configured: []
  property string editId: ""
  property string confirmDelete: ""
  property bool setupBusy: false
  property bool setupOk: false
  property string setupMessage: ""
  property var setupWarnings: []
  property bool advancedOpen: false
  // How long a password is kept, as checkmk-config does by default
  readonly property int defaultSessionHours: 8
  readonly property int defaultRememberDays: 30
  // The durations in the form, or the defaults while they are not a valid number
  readonly property int formHours: formDuration(hoursField.text, defaultSessionHours, 168)
  readonly property int formDays: formDuration(daysField.text, defaultRememberDays, 365)
  readonly property var editServer: {
    for (var i = 0; i < configured.length; i++) if (configured[i].id === editId) return configured[i]
    return null
  }

  function formDuration(text, fallback, max) {
    var t = text.trim()
    if (!/^[0-9]{1,4}$/.test(t)) return fallback
    var n = parseInt(t, 10)
    return n >= 1 && n <= max ? n : fallback
  }

  // "1 hour", "8 hours"
  function units(n, unit) {
    return n + " " + unit + (n === 1 ? "" : "s")
  }

  function showAbout() {
    if (view === "about") return
    aboutReturn = view === "edit" || view === "unlock" ? "servers" : view
    setView("about")
  }

  function showServers() {
    setView("servers")
    listProc.running = true
  }

  // An empty id adds a server
  function showEdit(id) {
    editId = id
    setupMessage = ""
    setupWarnings = []
    setupOk = false
    confirmDelete = ""
    var s = null
    for (var i = 0; i < configured.length; i++) if (configured[i].id === id) s = configured[i]
    nameField.text = s ? s.name : ""
    urlField.text = s ? s.url : ""
    userField.text = s ? s.user : ""
    secretField.text = ""
    serviceFilterField.text = s ? (s.serviceFilter || "") : ""
    hostFilterField.text = s ? (s.hostFilter || "") : ""
    insecureToggle.checked = !!s && s.insecure === true
    rememberToggle.checked = !!s && s.remember !== false
    muteToggle.checked = !!s && s.muted === true
    proxyField.text = s ? (s.proxy || "") : ""
    hoursField.text = String(s && s.sessionHours ? s.sessionHours : defaultSessionHours)
    daysField.text = String(s && s.rememberDays ? s.rememberDays : defaultRememberDays)
    advancedOpen = proxyField.text !== ""
    setView("edit")
    Qt.callLater(function() { (id ? nameField : urlField).forceActiveFocus() })
  }

  function setupInput() {
    return JSON.stringify({
      id: editId,
      name: nameField.text.trim(),
      url: urlField.text.trim(),
      user: userField.text.trim(),
      secret: secretField.text,
      serviceFilter: serviceFilterField.text.trim(),
      hostFilter: hostFilterField.text.trim(),
      insecure: insecureToggle.checked,
      remember: rememberToggle.checked,
      muted: muteToggle.checked,
      proxy: proxyField.text.trim(),
      // Only the shown one: the other keeps what the server has
      sessionHours: rememberToggle.checked ? "" : hoursField.text.trim(),
      rememberDays: rememberToggle.checked ? daysField.text.trim() : ""
    })
  }

  function runSetup(action) {
    if (setupBusy || !hostWidget) return
    setupBusy = true
    setupMessage = action === "save" ? "Saving…" : "Connecting…"
    setupWarnings = []
    setupProc.action = action
    setupProc.input = setupInput()
    setupProc.command = [hostWidget.configTool, action]
    setupProc.running = true
  }

  // A first request arms the deletion, the second one carries it out
  function requestDelete(id) {
    if (!id || deleteProc.running || !hostWidget) return
    if (confirmDelete !== id) {
      confirmDelete = id
      return
    }
    confirmDelete = ""
    deleteProc.command = [hostWidget.configTool, "delete", id]
    deleteProc.running = true
  }

  function configChanged() {
    listProc.running = true
    if (hostWidget) hostWidget.refresh()
  }

  // ---- About: name, version and credits come from manifest.json, plus the
  // commit when the plugin was installed from git
  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/$/, "")
  property var about: ({})
  property string commit: ""

  // Tokens of notifications and the views they open, from checkmk-notify
  FileView {
    id: notesFile
    path: root.hostWidget ? root.hostWidget.statusPath.replace(/status\.json$/, "notes.json") : ""
    printErrors: false
    blockLoading: true
  }

  function noteTarget(token) {
    notesFile.reload()
    var notes = {}
    try { notes = JSON.parse(notesFile.text()) || {} } catch (e) {}
    var target = notes[token]
    return typeof target === "string" && target !== "" ? target : "problems"
  }

  FileView {
    path: root.pluginDir + "/manifest.json"
    printErrors: false
    onLoaded: {
      try { root.about = JSON.parse(text()) } catch (e) { root.about = {} }
    }
  }

  Process {
    running: true
    command: ["git", "-C", root.pluginDir, "rev-parse", "--short", "HEAD"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.commit = text.trim()
    }
  }

  Process {
    id: listProc
    command: root.hostWidget ? [root.hostWidget.configTool, "list"] : []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var list = []
        try { list = JSON.parse(text) } catch (e) {}
        // An error, e.g. a servers.json that cannot be read, is not a list
        root.configured = Array.isArray(list) ? list : []
      }
    }
  }

  // Test or save. The settings, secret included, go over stdin, never argv.
  Process {
    id: setupProc
    property string action: ""
    property string input: ""
    stdinEnabled: true
    onStarted: {
      write(input + "\n")
      input = ""
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var result = null
        try { result = JSON.parse(text) } catch (e) {}
        root.setupBusy = false
        root.setupOk = !!result && result.ok === true
        root.setupMessage = result ? result.message : "The helper script failed"
        root.setupWarnings = result && result.warnings ? result.warnings : []
        if (root.setupOk && setupProc.action === "save") {
          root.editId = result.id
          secretField.text = ""
          root.configChanged()
          // Saved, but the setup is riskier than needed: stay so the warnings get read
          if (root.setupWarnings.length > 0) {
            listProc.running = true
            return
          }
          root.showServers()
          Qt.callLater(function() { root.selectWhere(function(r) { return r.id === result.id }) })
        }
      }
    }
  }

  Process {
    id: deleteProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.configChanged()
        if (root.view === "edit") root.showServers()
      }
    }
  }

  // ---- Unlocking a server that does not remember its secret
  property string unlockId: ""
  property string unlockReturn: "hosts"
  property bool unlockBusy: false
  property string unlockMessage: ""
  // Asked for the password of a disconnected server: it connects once accepted,
  // and Cancel leaves it disconnected
  property bool unlockConnects: false
  readonly property bool unlockRemembers: !!unlockServer && unlockServer.remember !== false
  readonly property int unlockHours: unlockServer && unlockServer.sessionHours ? unlockServer.sessionHours : defaultSessionHours
  readonly property int unlockDays: unlockServer && unlockServer.rememberDays ? unlockServer.rememberDays : defaultRememberDays
  readonly property var unlockServer: {
    for (var i = 0; i < configured.length; i++) if (configured[i].id === unlockId) return configured[i]
    for (var j = 0; j < polledServers.length; j++) if (polledServers[j].id === unlockId) return polledServers[j]
    return null
  }

  function showUnlock(id, connects) {
    if (view !== "unlock") unlockReturn = settingsView ? "servers" : mainView
    unlockId = id
    unlockConnects = connects === true
    unlockMessage = ""
    unlockField.text = ""
    setView("unlock")
    listProc.running = true
    Qt.callLater(function() { unlockField.forceActiveFocus() })
  }

  function runUnlock() {
    if (unlockBusy || !hostWidget || unlockField.text === "") return
    unlockBusy = true
    unlockMessage = "Checking…"
    unlockProc.input = JSON.stringify({ secret: unlockField.text })
    unlockField.text = ""
    unlockProc.command = [hostWidget.configTool, "unlock", unlockId]
    unlockProc.running = true
  }

  function lockServer(id) {
    if (!hostWidget) return
    lockProc.command = [hostWidget.configTool, "lock", id]
    lockProc.running = true
  }

  // A disconnected server is not polled. Its settings stay, and a remembered
  // password; one kept in memory only is forgotten. No password is needed, so a
  // locked server can be disconnected too. Connecting asks for the password when
  // there is none at hand.
  function toggleConnection(id) {
    if (!hostWidget || !id || connectProc.running) return
    var s = null
    for (var i = 0; i < configured.length; i++) if (configured[i].id === id) s = configured[i]
    if (!s) return
    // Without a password at hand, ask for it first and connect once it is accepted
    if (s.disconnected === true && (s.secretStore === "none" || (s.secretStore === "session" && s.unlocked !== true))) {
      showUnlock(id, true)
      return
    }
    connectProc.serverId = id
    connectProc.command = [hostWidget.configTool, s.disconnected === true ? "connect" : "disconnect", id]
    connectProc.running = true
  }

  // The secret goes over stdin, never argv, and is not kept in QML afterwards
  Process {
    id: unlockProc
    property string input: ""
    stdinEnabled: true
    onStarted: {
      write(input + "\n")
      input = ""
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var result = null
        try { result = JSON.parse(text) } catch (e) {}
        root.unlockBusy = false
        if (result && result.ok && root.unlockConnects) {
          root.unlockConnects = false
          connectProc.serverId = root.unlockId
          connectProc.command = [root.hostWidget.configTool, "connect", root.unlockId]
          connectProc.running = true
          root.setView(root.unlockReturn)
        } else if (result && result.ok) {
          root.configChanged()
          // Another locked server is next, otherwise back to where we came from
          var next = root.lockedServers.filter(function(s) { return s.id !== root.unlockId })
          if (next.length > 0 && root.unlockReturn !== "servers") root.showUnlock(next[0].id)
          else root.setView(root.unlockReturn)
        } else {
          root.unlockMessage = result ? result.message : "The helper script failed"
        }
      }
    }
  }

  Process {
    id: lockProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.configChanged()
    }
  }

  Process {
    id: connectProc
    property string serverId: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var result = null
        try { result = JSON.parse(text) } catch (e) {}
        if (result && result.ok && result.needsSecret) {
          root.configChanged()
          root.showUnlock(connectProc.serverId)
          return
        }
        if (root.view === "edit") {
          root.setupOk = !!result && result.ok === true
          root.setupMessage = result ? result.message : "The helper script failed"
          root.setupWarnings = []
        }
        root.configChanged()
      }
    }
  }

  Component.onCompleted: listProc.running = true

  // History of one metric: legend, area chart with warn/crit lines, time axis.
  // Hovering shows the value at that time.
  component MetricGraph: Column {
    id: metricGraph
    property var curve: null
    property var metric: null
    property int hoverIndex: -1

    readonly property var points: curve && curve.points ? curve.points : []
    readonly property var values: points.filter(function(v) { return v !== null })
    readonly property string unit: metric ? Model.metricUnit(metric) : ""
    readonly property real dataMax: values.length ? Math.max.apply(null, values) : 0
    readonly property real dataMin: values.length ? Math.min.apply(null, values) : 0
    readonly property real warn: metric ? parseFloat(metric.warn) : NaN
    readonly property real crit: metric ? parseFloat(metric.crit) : NaN
    readonly property real yMin: Math.min(0, dataMin)
    // Percentages up to 100, else a little headroom; levels count when they are near the data
    readonly property real yMax: {
      var top = dataMax
      if (unit === "%" && dataMax <= 100) top = 100
      ;[warn, crit].forEach(function(level) { if (!isNaN(level) && level <= dataMax * 1.5) top = Math.max(top, level) })
      top = top * (unit === "%" && top === 100 ? 1 : 1.1)
      return top > yMin ? top : yMin + 1
    }

    function format(value) { return value === null || value === undefined ? "–" : Model.formatValue(value, unit) }
    function timeAt(index) {
      var t = new Date((curve.start + index * curve.step) * 1000)
      return Qt.formatDateTime(t, curve.end - curve.start > 26 * 3600 ? "ddd d MMM HH:mm" : "HH:mm")
    }

    spacing: Style.space(4)

    Item {
      width: parent.width
      height: graphTitle.implicitHeight

      Text {
        id: graphTitle
        anchors.left: parent.left
        anchors.right: graphLegend.left
        anchors.rightMargin: Style.space(8)
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: metricGraph.metric ? Model.metricLabel(metricGraph.metric) : (metricGraph.curve ? metricGraph.curve.metric : "")
        color: root.fg
        opacity: 0.6
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        id: graphLegend
        anchors.right: parent.right
        textFormat: Text.PlainText
        text: metricGraph.curve && metricGraph.curve.error ? "no history"
          : metricGraph.hoverIndex >= 0
            ? metricGraph.timeAt(metricGraph.hoverIndex) + "  " + metricGraph.format(metricGraph.points[metricGraph.hoverIndex])
            : "min " + metricGraph.format(metricGraph.dataMin) + " · max " + metricGraph.format(metricGraph.dataMax)
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Canvas {
      id: canvas
      width: parent.width
      height: Style.space(64)
      visible: metricGraph.values.length > 0

      onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        var pts = metricGraph.points, n = pts.length
        if (n < 2) return
        var w = width, h = height, lo = metricGraph.yMin, hi = metricGraph.yMax
        function x(i) { return i / (n - 1) * w }
        function y(v) { return h - (v - lo) / (hi - lo) * (h - 2) - 1 }

        // Area and line, broken where Checkmk has no data
        var line = Color.accent
        ctx.lineWidth = 1.5
        ctx.strokeStyle = line
        ctx.fillStyle = Qt.rgba(line.r, line.g, line.b, 0.18)
        var i = 0
        while (i < n) {
          while (i < n && pts[i] === null) i++
          if (i >= n) break
          var first = i
          ctx.beginPath()
          ctx.moveTo(x(i), y(pts[i]))
          while (i < n && pts[i] !== null) { ctx.lineTo(x(i), y(pts[i])); i++ }
          var last = i - 1
          ctx.stroke()
          ctx.lineTo(x(last), h)
          ctx.lineTo(x(first), h)
          ctx.closePath()
          ctx.fill()
        }

        // Levels as dashed lines
        function level(value, color) {
          if (isNaN(value) || value < lo || value > hi) return
          ctx.save()
          ctx.setLineDash([4, 3])
          ctx.lineWidth = 1
          ctx.strokeStyle = color
          ctx.beginPath()
          ctx.moveTo(0, y(value))
          ctx.lineTo(w, y(value))
          ctx.stroke()
          ctx.restore()
        }
        level(metricGraph.warn, root.colorFor(1))
        level(metricGraph.crit, root.colorFor(2))

        // Hover marker
        if (metricGraph.hoverIndex >= 0) {
          ctx.strokeStyle = Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.5)
          ctx.lineWidth = 1
          ctx.beginPath()
          ctx.moveTo(x(metricGraph.hoverIndex), 0)
          ctx.lineTo(x(metricGraph.hoverIndex), h)
          ctx.stroke()
        }
      }

      // The baseline, also when everything is zero
      Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: 1
        color: root.fg
        opacity: 0.15
      }

      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onPositionChanged: function(mouse) {
          var n = metricGraph.points.length
          metricGraph.hoverIndex = n > 1 ? Math.max(0, Math.min(n - 1, Math.round(mouse.x / width * (n - 1)))) : -1
        }
        onExited: metricGraph.hoverIndex = -1
      }

      Connections {
        target: metricGraph
        function onHoverIndexChanged() { canvas.requestPaint() }
        function onCurveChanged() { canvas.requestPaint() }
      }
      onWidthChanged: requestPaint()
    }

    Item {
      visible: canvas.visible
      width: parent.width
      height: startLabel.implicitHeight

      Text {
        id: startLabel
        text: metricGraph.curve ? metricGraph.timeAt(0) : ""
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        anchors.right: parent.right
        text: "now"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  component FieldLabel: Row {
    property string label: ""
    property string hint: ""
    spacing: Style.space(8)
    topPadding: Style.space(4)
    Text {
      id: labelText
      text: parent.label
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }
    Text {
      anchors.baseline: labelText.baseline
      text: parent.hint
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.hostWidget || root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(560))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(700))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // The form fields need the keys themselves
      blocked: root.view === "edit" || root.view === "unlock"
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) root.moveCursor(dy)
        else root.moveSideways(dx)
      }
      onActivateRequested: root.activate(root.cursor)
      onCloseRequested: root.close()
      onDeleteRequested: if (root.view === "servers" && root.rows[root.cursor]) root.requestDelete(root.rows[root.cursor].id)
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "s") root.view === "servers" ? root.back() : root.showServers()
        else if (t === "i") root.view === "about" ? root.back() : root.showAbout()
        else if (t === "n" && root.view === "servers") root.showEdit("")
        else if (t === "g") root.cycleGraph()
        else if (t === "f" && !root.settingsView) root.cycleFilter()
        else if (t === "d" && root.view === "servers" && root.rows[root.cursor]) root.toggleConnection(root.rows[root.cursor].id)
        else if (t === "u") {
          var sel = root.view === "servers" ? root.rows[root.cursor] : null
          // A disconnected server is not polled, so there is nothing to lock or unlock
          if (sel && sel.disconnected) {}
          else if (sel && sel.secretStore !== "file") sel.unlocked ? root.lockServer(sel.id) : root.showUnlock(sel.id)
          else if (root.lockedServers.length > 0) root.showUnlock(root.lockedServers[0].id)
        }
        else if (t === "1") root.setView("hosts")
        else if (t === "2") root.setView("problems")
        else if (t === "\b") root.back()
        else if (t === "a" && root.view === "problems") { root.showAll = !root.showAll; root.stateFilter = -1; root.cursor = 0 }
        else if (t === "r" && root.hostWidget) root.hostWidget.refresh()
        else if (t === "o" && !root.settingsView) {
          var row = root.rows[root.cursor]
          root.openInCheckmk(row && row.link ? row.link : "")
        }
      }

      Flickable {
        id: scroll
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: column
          width: scroll.width
          spacing: Style.space(10)

          // ---- Header: title, last update, settings
          Item {
            width: parent.width
            height: title.implicitHeight

            Text {
              id: title
              text: "Checkmk"
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }

            Text {
              id: gear
              anchors.right: parent.right
              anchors.verticalCenter: title.verticalCenter
              text: "\u{f0493}"
              color: root.settingsView && root.view !== "about" ? Color.accent : (gearMouse.containsMouse ? root.fg : root.dim)
              font.family: root.fontFamily
              font.pixelSize: Style.font.title

              MouseArea {
                id: gearMouse
                anchors.fill: parent
                anchors.margins: -Style.space(4)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.settingsView && root.view !== "about" ? root.setView(root.mainView) : root.showServers()
              }
            }

            Text {
              id: info
              anchors.right: gear.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: title.verticalCenter
              text: "\u{f02fd}"
              color: root.view === "about" ? Color.accent : (infoMouse.containsMouse ? root.fg : root.dim)
              font.family: root.fontFamily
              font.pixelSize: Style.font.title

              MouseArea {
                id: infoMouse
                anchors.fill: parent
                anchors.margins: -Style.space(4)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.view === "about" ? root.back() : root.showAbout()
              }
            }

            Text {
              visible: !root.unconfigured
              anchors.right: info.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: title.verticalCenter
              textFormat: Text.PlainText
              text: !root.status ? "waiting for first poll" : "updated " + Model.age(root.now - root.status.checked) + " ago"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }

          // ---- The server list cannot be read: nothing works until it is fixed
          Text {
            visible: !!root.status && root.status.configError === true
            width: column.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: root.status && root.status.error ? root.status.error : ""
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          // ---- Servers that did not answer, their data is the last known
          Repeater {
            model: root.settingsView ? [] : root.polledServers.filter(function(s) { return !s.ok && !s.locked })
            Text {
              width: column.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: (root.multiServer ? modelData.name + " unreachable: " : "Unreachable: ") + modelData.error
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }

          // ---- Servers waiting for their secret
          Repeater {
            model: root.settingsView ? [] : root.lockedServers
            Row {
              spacing: Style.space(10)
              Text {
                id: lockedText
                textFormat: Text.PlainText
                text: "\u{f033e}  " + modelData.name + " is locked"
                color: root.colorFor(1)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
              Text {
                anchors.baseline: lockedText.baseline
                text: "unlock"
                color: Color.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                MouseArea {
                  anchors.fill: parent
                  anchors.margins: -Style.space(4)
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.showUnlock(modelData.id)
                }
              }
            }
          }

          // ---- Counts per state
          Row {
            visible: !root.settingsView
            spacing: Style.space(18)
            Repeater {
              model: root.stateCounts
              // Clicking a count shows only the services in that state
              Item {
                id: countEntry
                readonly property bool active: root.stateFilter === modelData.state
                width: countRow.implicitWidth
                height: countRow.implicitHeight
                // With a filter set the other counts step back
                opacity: modelData.count === 0 ? 0.45 : (root.stateFilter >= 0 && !active ? 0.6 : 1)

                Row {
                  id: countRow
                  spacing: Style.space(5)
                  Text {
                    id: countText
                    text: modelData.count
                    color: modelData.count > 0 ? root.colorFor(modelData.state) : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    font.bold: true
                  }
                  Text {
                    anchors.baseline: countText.baseline
                    text: Model.stateName(modelData.state)
                    color: countEntry.active ? root.fg : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                Rectangle {
                  visible: countEntry.active
                  anchors.top: parent.bottom
                  anchors.topMargin: Style.space(2)
                  width: parent.width
                  height: 2
                  color: Color.accent
                }

                MouseArea {
                  anchors.fill: parent
                  anchors.margins: -Style.space(4)
                  enabled: modelData.count > 0 || countEntry.active
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.filterState(modelData.state)
                }
              }
            }
          }

          PanelSeparator { foreground: root.fg }

          // ---- Tabs, or the way back
          Row {
            spacing: Style.space(16)

            Repeater {
              model: root.view === "host"
                ? [{ id: "back", label: "‹ HOSTS" },
                   { id: "title", label: root.currentHost.toUpperCase()
                     + (root.multiServer && root.hostInfo ? " · " + root.hostInfo.serverName.toUpperCase() : "") }]
                : root.view === "servers"
                ? [{ id: "back", label: "‹ BACK" }, { id: "title", label: "SERVERS " + root.configured.length }]
                : root.view === "about"
                ? [{ id: "back", label: "‹ BACK" }, { id: "title", label: "ABOUT" }]
                : root.view === "unlock"
                ? [{ id: "back", label: "‹ BACK" }, { id: "title", label: "PASSWORD FOR " + (root.unlockServer ? root.unlockServer.name.toUpperCase() : "") }]
                : root.view === "edit"
                ? (root.unconfigured ? [{ id: "title", label: "ADD A CHECKMK SERVER" }]
                   : [{ id: "back", label: "‹ SERVERS" },
                      { id: "title", label: root.editServer ? root.editServer.name.toUpperCase() : "NEW SERVER" }])
                : [{ id: "hosts", label: "HOSTS " + root.hosts.length },
                   { id: "problems", label: (root.view === "problems" && root.stateFilter >= 0
                     ? Model.stateName(root.stateFilter) + " SERVICES " + root.serviceRowsList.length
                     : root.showAll ? "ALL SERVICES " + root.services.length
                     : "PROBLEMS " + Model.problems(root.services, true).length) }]

              PanelSectionHeader {
                readonly property bool current: modelData.id === root.view || modelData.id === "title"
                text: modelData.label
                foreground: root.fg
                fontFamily: root.fontFamily
                color: current ? root.fg : Qt.darker(root.fg, 1.9)

                Rectangle {
                  visible: modelData.id === root.view
                  anchors.top: parent.bottom
                  anchors.topMargin: Style.space(3)
                  width: parent.width
                  height: 2
                  color: Color.accent
                }

                MouseArea {
                  anchors.fill: parent
                  enabled: modelData.id !== "title"
                  cursorShape: Qt.PointingHandCursor
                  onClicked: modelData.id === "back" ? root.back() : root.setView(modelData.id)
                }
              }
            }
          }

          Text {
            visible: root.rows.length === 0 && !root.settingsView
            textFormat: Text.PlainText
            text: !root.status ? "No data yet"
              : root.status.disconnected ? "All servers are disconnected. Press s to connect one."
              : root.view === "hosts" ? "No hosts"
              : root.stateFilter >= 0 ? "No " + Model.stateName(root.stateFilter) + " services"
              : "All " + root.services.length + " services OK"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          // ---- Host list: one row per host, coloured by its worst service, grouped by server
          Column {
            visible: root.view === "hosts"
            width: parent.width
            spacing: Style.space(2)

            Repeater {
              id: hostRepeater
              model: root.hostRowsList

              Column {
                id: hostEntry
                required property var modelData
                required property int index
                readonly property bool firstOfServer: index === 0 || root.hostRowsList[index - 1].server !== modelData.server
                readonly property var serverInfo: {
                  for (var i = 0; i < root.polledServers.length; i++)
                    if (root.polledServers[i].id === modelData.server) return root.polledServers[i]
                  return null
                }
                width: parent.width

                // Server heading, only with more than one server
                Row {
                  visible: root.multiServer && hostEntry.firstOfServer
                  spacing: Style.space(8)
                  topPadding: hostEntry.index === 0 ? 0 : Style.space(10)
                  bottomPadding: Style.space(4)

                  Text {
                    id: serverHeading
                    textFormat: Text.PlainText
                    text: hostEntry.modelData.serverName.toUpperCase()
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                    font.letterSpacing: 1
                  }
                  Text {
                    anchors.baseline: serverHeading.baseline
                    visible: !!hostEntry.serverInfo && !hostEntry.serverInfo.ok
                    textFormat: Text.PlainText
                    text: hostEntry.serverInfo && hostEntry.serverInfo.locked ? "locked, last known state" : "unreachable, last known state"
                    color: hostEntry.serverInfo && hostEntry.serverInfo.locked ? root.colorFor(1) : root.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                Rectangle {
                  id: hostRow
                  readonly property bool selected: hostEntry.index === root.cursor
                  width: parent.width
                  height: hostName.implicitHeight + Style.space(14)
                  radius: Math.min(6, Style.cornerRadius)
                  color: selected || hostMouse.containsMouse ? Style.hoverFillFor(root.fg, Color.accent) : "transparent"
                  opacity: hostEntry.modelData.stale ? 0.6 : 1

                  Rectangle {
                    id: hostDot
                    x: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(10)
                    height: width
                    radius: width / 2
                    color: root.hostColorFor(hostEntry.modelData.state)
                  }

                  Text {
                    id: hostName
                    anchors.left: hostDot.right
                    anchors.leftMargin: Style.space(10)
                    anchors.right: hostCounts.left
                    anchors.rightMargin: Style.space(8)
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: hostEntry.modelData.host + (hostEntry.modelData.down ? "  DOWN" : "")
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }

                  Row {
                    id: hostCounts
                    anchors.right: chevron.left
                    anchors.rightMargin: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(10)

                    Repeater {
                      model: Model.hostCounts(hostEntry.modelData)
                      Text {
                        textFormat: Text.PlainText
                        text: modelData.count + " " + Model.stateName(modelData.state)
                        color: modelData.state === 0 ? root.dim : root.colorFor(modelData.state)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        font.bold: modelData.state !== 0
                      }
                    }
                  }

                  Text {
                    id: chevron
                    anchors.right: parent.right
                    anchors.rightMargin: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    text: "›"
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                  }

                  MouseArea {
                    id: hostMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openHost(hostEntry.modelData.server, hostEntry.modelData.host)
                  }
                }
              }
            }
          }

          // ---- Service list: problems, all services, or the services of one host
          Column {
            visible: root.view === "problems" || root.view === "host"
            width: parent.width
            spacing: Style.space(2)

            Repeater {
              id: serviceRepeater
              model: root.serviceRowsList

              Column {
                id: serviceEntry
                required property var modelData
                required property int index
                // The problems list groups the services by host, under a heading
                readonly property var previous: index > 0 ? root.serviceRowsList[index - 1] : null
                readonly property bool startsHost: root.view === "problems"
                  && (!previous || previous.host !== modelData.host || previous.server !== modelData.server)
                width: parent.width
                spacing: Style.space(2)

                Item {
                  visible: serviceEntry.startsHost
                  width: parent.width
                  height: hostHeading.implicitHeight + (serviceEntry.index > 0 ? Style.space(10) : Style.space(2))

                  Text {
                    id: hostHeading
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(8)
                    anchors.bottom: parent.bottom
                    width: Math.min(implicitWidth, parent.width - Style.space(16))
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: serviceEntry.modelData.host
                      + (root.multiServer ? "  ·  " + serviceEntry.modelData.serverName : "")
                    color: headingMouse.containsMouse ? Color.accent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true

                    // Opens the host, as in the hosts list
                    MouseArea {
                      id: headingMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.openHost(serviceEntry.modelData.server, serviceEntry.modelData.host)
                    }
                  }
                }

                Rectangle {
                  id: row
                  readonly property var modelData: serviceEntry.modelData
                  readonly property int index: serviceEntry.index
                  readonly property bool selected: index === root.cursor
                  readonly property string rowKey: root.rowKey(modelData)
                  readonly property bool isExpanded: root.expanded === rowKey
                  readonly property bool hasGraph: isExpanded && root.graph.key === rowKey

                  width: parent.width
                  height: rowContent.implicitHeight + Style.space(12)
                  radius: Math.min(6, Style.cornerRadius)
                  // An expanded row keeps the plain background, so its metrics read like
                  // the network panel's details; an accent bar marks it instead
                  color: !isExpanded && (selected || rowMouse.containsMouse) ? Style.hoverFillFor(root.fg, Color.accent) : "transparent"
                  opacity: modelData.handled || modelData.stale ? 0.55 : 1

                  Rectangle {
                    visible: row.isExpanded
                    width: 2
                    height: parent.height
                    radius: 1
                    color: Color.accent
                  }

                  Text {
                    id: stateTag
                    x: Style.space(8)
                    y: Style.space(6)
                    width: Style.space(44)
                    text: Model.stateName(row.modelData.state)
                    color: root.colorFor(row.modelData.state)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }

                  MouseArea {
                    id: rowMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                      root.cursor = row.index
                      root.expanded = row.isExpanded ? "" : root.rowKey(row.modelData)
                    }
                    onDoubleClicked: root.openInCheckmk(row.modelData.link)
                  }

                  Column {
                    id: rowContent
                    anchors.left: stateTag.right
                    anchors.right: parent.right
                    anchors.rightMargin: Style.space(8)
                    y: Style.space(6)
                    spacing: Style.space(2)

                    Item {
                      width: parent.width
                      height: serviceText.implicitHeight

                      Text {
                        id: serviceText
                        anchors.left: parent.left
                        anchors.right: ageText.left
                        anchors.rightMargin: Style.space(8)
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: row.modelData.service
                        color: root.fg
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        font.bold: true
                      }
                      Text {
                        id: ageText
                        anchors.right: parent.right
                        textFormat: Text.PlainText
                        text: Model.age(root.now - row.modelData.since)
                          + (row.modelData.handled ? " · handled" : "")
                          + (row.modelData.stale ? " · stale" : "")
                          + (row.modelData.soft && row.modelData.state !== 0 ? " · soft" : "")
                          + (row.modelData.overdue && !row.modelData.stale ? " · overdue" : "")
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }

                    Text {
                      width: parent.width
                      wrapMode: Text.Wrap
                      maximumLineCount: row.isExpanded ? 20 : (row.modelData.state === 0 ? 1 : 2)
                      elide: Text.ElideRight
                      textFormat: Text.PlainText
                      text: row.isExpanded ? Model.detailsText(row.modelData) : row.modelData.output
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }

                    // When the data was produced and how often the service is checked
                    Text {
                      visible: row.isExpanded && text !== ""
                      width: parent.width
                      elide: Text.ElideRight
                      textFormat: Text.PlainText
                      text: row.isExpanded ? Model.timingText(row.modelData, root.now) : ""
                      color: row.modelData.overdue ? Model.WARN_COLOR : root.dim
                      opacity: row.modelData.overdue ? 1 : 0.8
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }

                    // ---- Metrics of the expanded service, laid out like the network panel's details
                    Item {
                      visible: metricsGrid.visible
                      width: 1
                      height: Style.space(4)
                    }

                    GridLayout {
                      id: metricsGrid
                      visible: row.isExpanded && row.modelData.metrics.length > 0
                      width: parent.width
                      columns: row.modelData.metrics.length > 1 ? 4 : 2
                      columnSpacing: Style.space(16)
                      rowSpacing: Style.spacing.labelGap

                      // Two cells per metric: label, value
                      Repeater {
                        model: row.isExpanded
                          ? [].concat.apply([], row.modelData.metrics.map(function(m) {
                              return [{ value: false, metric: m }, { value: true, metric: m }]
                            }))
                          : []

                        Text {
                          id: metricCell
                          readonly property int level: Model.metricState(modelData.metric)
                          readonly property string levels: Model.metricLevels(modelData.metric)

                          Layout.fillWidth: modelData.value
                          horizontalAlignment: modelData.value ? Text.AlignRight : Text.AlignLeft
                          textFormat: Text.PlainText
                          elide: Text.ElideRight
                          text: modelData.value ? Model.metricValue(modelData.metric) : Model.metricLabel(modelData.metric)
                          color: modelData.value && level > 0 ? root.colorFor(level) : root.fg
                          opacity: modelData.value ? 1 : 0.6
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          font.bold: modelData.value && level > 0

                          HoverHandler {
                            id: metricHover
                            enabled: modelData.value && metricCell.levels !== ""
                          }

                          PanelToolTip {
                            visible: metricHover.hovered
                            text: metricCell.levels
                            fontFamily: root.fontFamily
                          }
                        }
                      }
                    }

                    // ---- History: range pills, then one graph per metric
                    Row {
                      visible: row.isExpanded && row.modelData.metrics.length > 0 && !row.modelData.stale
                      topPadding: Style.space(8)
                      spacing: Style.space(6)

                      Text {
                        anchors.verticalCenter: rangePills.verticalCenter
                        anchors.verticalCenterOffset: Style.space(4)
                        text: "History"
                        color: root.fg
                        opacity: 0.6
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        rightPadding: Style.space(4)
                      }

                      Row {
                        id: rangePills
                        spacing: Style.space(6)

                        Repeater {
                          model: root.graphRanges
                          Button {
                            text: modelData.id
                            selected: root.graph.key === row.rowKey && root.graph.range === modelData.id
                            bordered: true
                            foreground: root.fg
                            fontFamily: root.fontFamily
                            fontSize: Style.font.caption
                            verticalPadding: Style.space(2)
                            horizontalPadding: Style.space(8)
                            onClicked: root.showGraph(row.modelData, modelData.id)
                          }
                        }
                      }
                    }

                    Text {
                      visible: row.hasGraph && (!!root.graph.loading || !!root.graph.error)
                      width: parent.width
                      topPadding: Style.space(6)
                      wrapMode: Text.Wrap
                      textFormat: Text.PlainText
                      text: root.graph.loading ? "Loading…" : (root.graph.error || "")
                      color: root.graph.loading ? root.dim : root.urgent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }

                    Column {
                      visible: row.hasGraph && !!root.graph.data
                      width: parent.width
                      topPadding: Style.space(8)
                      spacing: Style.space(12)

                      Repeater {
                        model: row.hasGraph && root.graph.data ? root.graph.data.curves : []

                        MetricGraph {
                          width: parent.width
                          curve: modelData
                          metric: row.modelData.metrics.filter(function(m) { return m.name === modelData.metric })[0] || null
                        }
                      }
                    }

                    Text {
                      visible: row.isExpanded
                      topPadding: Style.space(4)
                      text: "open in Checkmk ↗"
                      color: Color.accent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption

                      MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.openInCheckmk(row.modelData.link)
                      }
                    }
                  }
                }
              }
            }
          }

          // ---- Server list
          Column {
            visible: root.view === "servers"
            width: parent.width
            spacing: Style.space(2)

            Repeater {
              id: serverRepeater
              model: root.serverRowsList

              Rectangle {
                id: serverRow
                required property var modelData
                required property int index
                readonly property bool selected: index === root.cursor
                readonly property bool confirming: root.confirmDelete === modelData.id
                // The actions show on the selected row and under the mouse: a click on
                // the row itself opens the form
                readonly property bool active: selected || serverMouse.containsMouse

                width: parent.width
                height: serverContent.implicitHeight + Style.space(14)
                radius: Math.min(6, Style.cornerRadius)
                color: selected || serverMouse.containsMouse ? Style.hoverFillFor(root.fg, Color.accent) : "transparent"

                MouseArea {
                  id: serverMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.showEdit(serverRow.modelData.id)
                }

                Rectangle {
                  id: serverDot
                  x: Style.space(10)
                  y: Style.space(7) + (serverName.implicitHeight - height) / 2
                  width: Style.space(10)
                  height: width
                  radius: width / 2
                  // A disconnected server gets a ring instead of a dot: the shape tells it
                  // apart in any theme, where a colour may look like the others
                  color: serverRow.modelData.disconnected ? "transparent"
                    : !serverRow.modelData.polled ? root.dim
                    : serverRow.modelData.ok ? Model.OK_COLOR
                    : serverRow.modelData.locked ? root.colorFor(1) : root.urgent
                  border.width: serverRow.modelData.disconnected ? Style.space(2) : 0
                  border.color: root.dim
                }

                Column {
                  id: serverContent
                  anchors.left: serverDot.right
                  anchors.leftMargin: Style.space(10)
                  anchors.right: serverActions.left
                  anchors.rightMargin: Style.space(10)
                  y: Style.space(7)
                  spacing: Style.space(2)

                  Text {
                    id: serverName
                    width: parent.width
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: serverRow.modelData.name
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }
                  Text {
                    width: parent.width
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                    text: serverRow.modelData.user + " @ " + serverRow.modelData.url
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                  Text {
                    visible: serverRow.modelData.polled && !serverRow.modelData.ok && !serverRow.modelData.locked
                    width: parent.width
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: serverRow.modelData.error
                    color: root.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }

                Row {
                  id: serverActions
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(10)
                  y: Style.space(7)
                  spacing: Style.space(12)

                  Text {
                    textFormat: Text.PlainText
                    text: serverRow.modelData.disconnected ? "disconnected"
                      : (!serverRow.modelData.polled ? "not polled yet"
                        : serverRow.modelData.hosts + (serverRow.modelData.hosts === 1 ? " host" : " hosts"))
                        + (serverRow.modelData.muted ? " · muted" : "")
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                  // Time left of the password, or locked; nothing to say while disconnected
                  Text {
                    visible: !serverRow.modelData.disconnected
                      && (serverRow.modelData.secretStore === "session" || serverRow.modelData.secretStore === "none"
                        || serverRow.modelData.expires !== "")
                    textFormat: Text.PlainText
                    text: serverRow.modelData.unlocked ? serverRow.modelData.expires + " left · lock" : "locked · unlock"
                    color: serverRow.modelData.unlocked ? root.dim : root.colorFor(1)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall

                    MouseArea {
                      anchors.fill: parent
                      anchors.margins: -Style.space(4)
                      cursorShape: Qt.PointingHandCursor
                      onClicked: serverRow.modelData.unlocked ? root.lockServer(serverRow.modelData.id) : root.showUnlock(serverRow.modelData.id)
                    }
                  }
                  Text {
                    // A disconnected server always offers to connect again
                    visible: (serverRow.active || serverRow.modelData.disconnected) && !serverRow.confirming
                    text: serverRow.modelData.disconnected ? "connect" : "disconnect"
                    color: serverRow.modelData.disconnected ? Color.accent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall

                    MouseArea {
                      anchors.fill: parent
                      anchors.margins: -Style.space(4)
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.toggleConnection(serverRow.modelData.id)
                    }
                  }
                  Text {
                    visible: serverRow.active || serverRow.confirming
                    text: serverRow.confirming ? "remove? x again" : "remove"
                    color: serverRow.confirming ? root.urgent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall

                    MouseArea {
                      anchors.fill: parent
                      anchors.margins: -Style.space(4)
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.requestDelete(serverRow.modelData.id)
                    }
                  }
                }
              }
            }

            Button {
              text: "+ Add server"
              bordered: true
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: root.showEdit("")
            }
          }

          // ---- About: name, version and credits
          Column {
            visible: root.view === "about"
            width: parent.width
            spacing: Style.space(4)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: (root.about.name || "Checkmk status for Omarchy") + " " + (root.about.version || "")
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              font.bold: true
            }

            Text {
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: root.about.description || ""
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Column {
              width: parent.width
              topPadding: Style.space(8)
              spacing: Style.space(4)

              Repeater {
                model: [
                  { label: "Version", value: (root.about.version || "?") + (root.commit ? " (commit " + root.commit + ")" : "") },
                  { label: "Author", value: root.about.author || "" },
                  { label: "License", value: root.about.license || "" },
                  { label: "Homepage", value: String(root.about.homepage || "").replace(/^https?:\/\//, ""),
                    link: root.about.homepage || "" }
                ].filter(function(r) { return r.value })

                Row {
                  required property var modelData
                  width: parent.width
                  spacing: Style.space(12)

                  Text {
                    width: Style.space(80)
                    textFormat: Text.PlainText
                    text: modelData.label
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }

                  Text {
                    width: parent.width - Style.space(92)
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: modelData.value
                    color: linkMouse.containsMouse ? Color.accent : root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.underline: linkMouse.containsMouse

                    MouseArea {
                      id: linkMouse
                      anchors.fill: parent
                      enabled: !!modelData.link
                      hoverEnabled: true
                      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                      onClicked: root.openInCheckmk(modelData.link)
                    }
                  }
                }
              }
            }

            Text {
              width: parent.width
              topPadding: Style.space(8)
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: "Checkmk is a trademark of Checkmk GmbH. This plugin is not affiliated with or endorsed by Checkmk GmbH."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // ---- Add or edit a server
          Column {
            visible: root.view === "edit"
            width: parent.width
            spacing: Style.space(8)

            FieldLabel { label: "Name"; hint: "shown in the panel, e.g. Production" }
            TextField {
              id: nameField
              width: parent.width
              placeholderText: "defaults to the host name of the URL"
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: urlField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            FieldLabel { label: "Site URL"; hint: "everything before /check_mk/" }
            TextField {
              id: urlField
              width: parent.width
              placeholderText: "https://monitoring.example.com/mysite"
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: userField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            FieldLabel { label: "User"; hint: "an automation user with read-only rights" }
            TextField {
              id: userField
              width: parent.width
              placeholderText: "omarchy"
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: secretField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            FieldLabel { label: "Password or automation secret"; hint: "" }
            TextField {
              id: secretField
              width: parent.width
              password: true
              placeholderText: !root.editServer ? ""
                : root.editServer.secretStore === "keyring" ? "remembered, leave empty to keep"
                : root.editServer.secretStore === "file" ? "saved in a file, leave empty to keep"
                : root.editServer.unlocked ? "unlocked, leave empty to keep"
                : ""
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: serviceFilterField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            FieldLabel { label: "Services"; hint: "regular expression, empty for all" }
            TextField {
              id: serviceFilterField
              width: parent.width
              placeholderText: "e.g. ^PostgreSQL|Memory|CPU"
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: hostFilterField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            FieldLabel { label: "Hosts"; hint: "regular expression, empty for all" }
            TextField {
              id: hostFilterField
              width: parent.width
              placeholderText: "e.g. ^vm-db"
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: rememberToggle.checked ? daysField : hoursField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            Toggle {
              id: rememberToggle
              width: parent.width
              checked: false
              label: "Remember password"
              description: checked ? "Saved in the desktop keyring for " + root.units(root.formDays, "day") + ", then asked again"
                : "Asked after each login and kept in memory for " + root.units(root.formHours, "hour") + ", never saved"
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: checked = !checked
            }

            // How long the password is kept: in memory, or in the keyring with Remember password
            FieldLabel {
              visible: !rememberToggle.checked
              label: "Keep in memory for"
              hint: "hours, 1 to 168"
            }
            TextField {
              id: hoursField
              visible: !rememberToggle.checked
              width: parent.width
              placeholderText: String(root.defaultSessionHours)
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: root.advancedOpen ? proxyField : nameField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            FieldLabel {
              visible: rememberToggle.checked
              label: "Remember for"
              hint: "days, 1 to 365"
            }
            TextField {
              id: daysField
              visible: rememberToggle.checked
              width: parent.width
              placeholderText: String(root.defaultRememberDays)
              foreground: root.fg
              font.family: root.fontFamily
              KeyNavigation.tab: root.advancedOpen ? proxyField : nameField
              Keys.onEscapePressed: root.back()
              onAccepted: root.runSetup("test")
            }

            Text {
              visible: rememberToggle.checked
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: "Anything running in your session can read a saved password. Only remember the password of a read-only account."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Toggle {
              id: insecureToggle
              width: parent.width
              label: "Accept self-signed certificates"
              description: "Only for servers without a trusted TLS certificate"
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: checked = !checked
            }

            Toggle {
              id: muteToggle
              width: parent.width
              label: "Mute notifications"
              description: "Still polled and shown, but no desktop notifications from this server"
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: checked = !checked
            }

            // ---- Advanced: reaching a server on another network through a tunnel
            Button {
              text: (root.advancedOpen ? "\u{f0140}" : "\u{f0142}") + "  Advanced"
              foreground: root.dim
              fontFamily: root.fontFamily
              onClicked: root.advancedOpen = !root.advancedOpen
            }

            Column {
              visible: root.advancedOpen
              width: parent.width
              spacing: Style.space(8)

              FieldLabel { label: "Proxy"; hint: "for a server only reachable through a tunnel" }
              TextField {
                id: proxyField
                width: parent.width
                placeholderText: "e.g. localhost:1080 for ssh -D 1080 jumphost"
                foreground: root.fg
                font.family: root.fontFamily
                KeyNavigation.tab: nameField
                Keys.onEscapePressed: root.back()
                onAccepted: root.runSetup("test")
              }

              Text {
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: "A bare host:port is a SOCKS5 proxy that also looks up the host names "
                  + "through the tunnel. Use http://host:port for an HTTP proxy. The tunnel itself "
                  + "has to be open; the widget does not start it."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Item {
              width: parent.width
              height: formButtons.implicitHeight

              Row {
                id: formButtons
                spacing: Style.space(8)

                Button {
                  text: "Test connection"
                  bordered: true
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  onClicked: root.runSetup("test")
                }
                Button {
                  text: "Save"
                  bordered: true
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  onClicked: root.runSetup("save")
                }
                Button {
                  visible: !root.unconfigured
                  text: "Cancel"
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  onClicked: root.back()
                }
              }

              Row {
                visible: !!root.editServer
                anchors.right: parent.right
                spacing: Style.space(8)

                // Takes effect right away, without Save: no password needed
                Button {
                  text: root.editServer && root.editServer.disconnected === true ? "Connect" : "Disconnect"
                  foreground: root.dim
                  fontFamily: root.fontFamily
                  onClicked: root.toggleConnection(root.editId)
                }
                Button {
                  text: root.confirmDelete === root.editId ? "Really remove?" : "Remove"
                  foreground: root.confirmDelete === root.editId ? root.urgent : root.dim
                  fontFamily: root.fontFamily
                  onClicked: root.requestDelete(root.editId)
                }
              }
            }

            Text {
              visible: root.setupMessage !== ""
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: root.setupMessage
              color: root.setupBusy ? root.dim : (root.setupOk ? Model.OK_COLOR : root.urgent)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Repeater {
              model: root.setupBusy ? [] : root.setupWarnings
              Text {
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: "\u{f0026}  " + modelData
                color: root.colorFor(1)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            Text {
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: "Tip: in Checkmk create a user under Setup › Users with the role Guest user and the "
                + "authentication option Automation secret."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // ---- Unlock a server
          Column {
            visible: root.view === "unlock"
            width: parent.width
            spacing: Style.space(8)

            Text {
              width: parent.width
              elide: Text.ElideMiddle
              textFormat: Text.PlainText
              text: root.unlockServer ? root.unlockServer.user + " @ " + root.unlockServer.url : ""
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            FieldLabel {
              label: "Password or automation secret"
              hint: root.unlockRemembers ? "remembered for " + root.units(root.unlockDays, "day") : "kept in memory only"
            }
            TextField {
              id: unlockField
              width: parent.width
              password: true
              enabled: !root.unlockBusy
              foreground: root.fg
              font.family: root.fontFamily
              Keys.onEscapePressed: root.back()
              onAccepted: root.runUnlock()
            }

            Row {
              spacing: Style.space(8)
              Button {
                text: root.unlockConnects ? "Connect" : "Unlock"
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.runUnlock()
              }
              Button {
                text: "Cancel"
                foreground: root.fg
                fontFamily: root.fontFamily
                onClicked: root.back()
              }
            }

            Text {
              visible: root.unlockMessage !== ""
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: root.unlockMessage
              color: root.unlockBusy ? root.dim : root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Text {
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: root.unlockRemembers
                ? "The remembered password of this server expired or was locked. Entering it again remembers it for another " + root.units(root.unlockDays, "day") + "."
                : "This server does not remember its password. It stays unlocked for " + root.units(root.unlockHours, "hour") + " or until you lock it in the server list, and is never saved."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          PanelSeparator { foreground: root.fg }

          Text {
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: root.view === "unlock" ? (root.unlockConnects ? "enter connect · esc cancel" : "enter unlock · esc back")
              : root.view === "edit" ? "tab next field · enter test · esc back"
              : root.view === "about" ? "click the homepage to open it · i/h back"
              : root.view === "servers" ? "enter edit · n add · x remove · d disconnect/connect · u lock/unlock · i about · h back"
              : root.view === "hosts" ? "enter/l open host · 2 problems · f filter · o host in Checkmk · r refresh · s servers"
              : root.view === "host" ? "enter details, again opens Checkmk · f filter · h/backspace back · o open in Checkmk"
              : "enter details, again opens Checkmk · a " + (root.showAll ? "problems only" : "all services")
                + " · f filter · 1 hosts · r refresh"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
  }
}
