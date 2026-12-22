#!/usr/bin/osascript -l JavaScript
// Switches on a macOS privacy permission for the terminal running this, and answers macOS's and apps'
// boxes, through the Accessibility API. It needs the terminal to have Accessibility already. Written
// in JavaScript for Automation because macOS runs that as it is: Swift needs Apple's command line
// tools, and its first compile on a new Mac takes a minute.
//
//   macos-access.js grant screen-recording|full-disk-access <terminal's .app path>
//   macos-access.js answer <bundle ID of the app showing the box> <words in the box> <button>
//
// Prints what it did. Fails (exit 1) when the switch isn't on or there is no such box.
// English macOS only: it matches wording. Set ACCESS_DEBUG=1 to print what it sees.
ObjC.import('AppKit')
ObjC.import('ApplicationServices')
ObjC.bindFunction('AXUIElementCreateApplication', ['id', ['int']])
ObjC.bindFunction('AXUIElementCopyAttributeValue', ['int', ['id', 'id', 'id *']])
ObjC.bindFunction('AXUIElementPerformAction', ['int', ['id', 'id']])
ObjC.bindFunction('CGRequestScreenCaptureAccess', ['bool', []])

const SETTINGS = 'com.apple.systempreferences'
const NOTIFICATIONS = 'com.apple.UserNotificationCenter'

function attr(element, name) {
  const ref = Ref()
  return $.AXUIElementCopyAttributeValue(element, $(name), ref) === 0 ? ref[0] : undefined
}
function value(element, name) {
  const raw = attr(element, name)
  return raw === undefined ? undefined : ObjC.unwrap(raw)
}
function list(element, name) {
  const raw = attr(element, name)
  const items = []
  if (raw) for (let i = 0; i < Number(raw.count); i++) items.push(raw.objectAtIndex(i))
  return items
}
function windows(bundle) {
  const running = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(bundle)
  const found = []
  for (let i = 0; i < Number(running.count); i++) {
    found.push(...list($.AXUIElementCreateApplication(running.objectAtIndex(i).processIdentifier), 'AXWindows'))
  }
  return found
}
function all(element, depth = 0) {
  return depth > 40 ? [] : [element, ...list(element, 'AXChildren').flatMap((child) => all(child, depth + 1))]
}
const press = (element) => $.AXUIElementPerformAction(element, $('AXPress')) === 0
function wait(seconds, done) {
  const end = Date.now() + seconds * 1000
  for (;;) {
    const result = done()
    if (result || Date.now() > end) return result
    delay(0.2)
  }
}
const words = (element) => ['AXValue', 'AXTitle', 'AXDescription'].map((name) => value(element, name)).filter((v) => typeof v === 'string').join(' ')

function answer(bundle, wording, button) {
  for (const window of windows(bundle)) {
    const elements = all(window)
    if (!elements.map(words).join(' ').includes(wording)) continue
    const target = elements.find((e) => value(e, 'AXRole') === 'AXButton' && [value(e, 'AXTitle'), value(e, 'AXDescription')].includes(button))
    if (target && press(target)) return true
  }
  return false
}

function grant(service, appPath) {
  const pane = { 'screen-recording': 'Privacy_ScreenCapture', 'full-disk-access': 'Privacy_AllFiles' }[service]
  const info = $.NSBundle.bundleWithPath(appPath).infoDictionary
  const name = ObjC.unwrap(info.objectForKey('CFBundleDisplayName')) || ObjC.unwrap(info.objectForKey('CFBundleName')) || appPath.replace(/.*\/|\.app\/?$/g, '')
  // Asking for the access is what adds the terminal, switched off, to the list in System Settings.
  if (service === 'screen-recording') {
    // The process that shows macOS's permission boxes ignores this request if its box for Accessibility
    // was denied. macOS starts it again when it's needed.
    const stop = $.NSTask.launchedTaskWithLaunchPathArguments('/usr/bin/killall', ['-q', 'universalAccessAuthWarn'])
    stop.waitUntilExit
    $.CGRequestScreenCaptureAccess()
  } else $.NSFileManager.defaultManager.contentsOfDirectoryAtPathError($('~/Library/Safari').stringByExpandingTildeInPath, null)

  $.NSWorkspace.sharedWorkspace.openURL($.NSURL.URLWithString(`x-apple.systempreferences:com.apple.preference.security?${pane}`))
  const inSettings = (match) => windows(SETTINGS).flatMap((w) => all(w)).find(match)
  const toggle = () => inSettings((e) => value(e, 'AXIdentifier') === `${name}_Toggle`)
  const on = () => { const t = toggle(); return t !== undefined && Number(value(t, 'AXValue')) === 1 }
  // agent-default (not a user rule): 2026-12-21. Nothing says when the list is complete.
  if (!wait(60, toggle)) throw new Error(`${name} isn't in the ${service} list`)
  if (on()) return `${name}: ${service} is already on`
  press(toggle())

  // macOS may ask for the Mac password or Touch ID, which only the user can answer, and then offers
  // to quit and reopen the terminal. That would end this setup, so choose Later.
  const asked = () => windows('com.apple.SecurityAgent').length > 0 || inSettings((e) => value(e, 'AXSubrole') === 'AXSecureTextField')
  const later = () => { const b = inSettings((e) => value(e, 'AXRole') === 'AXButton' && value(e, 'AXTitle') === 'Later'); return b !== undefined && press(b) }
  // A busy Mac can take a long time over any of this, so wait for what happens rather than for a time:
  // the switch goes on, by this press or by the user's hand, or the user closes the password request.
  let wasAsked = false
  while (!on()) {
    later()
    // A company's settings can lock the switch.
    const locked = toggle()
    if (locked !== undefined && value(locked, 'AXEnabled') === false && !asked()) throw new Error(`${name}: ${service} is off and its switch is locked`)
    if (asked()) wasAsked = true
    else if (wasAsked && !wait(5, on)) throw new Error(`${name}: ${service} is still off; the password request was closed`)
    delay(0.2)
  }
  // The offer to quit comes just after the switch goes on. Left unanswered, it is harmless.
  wait(3, later)
  return `${name}: ${service} is on`
}

function run(argv) {
  if (!$.AXIsProcessTrusted()) throw new Error("this terminal has no Accessibility")
  const [action, ...args] = argv
  if (action === 'grant' && args.length === 2) return grant(...args)
  if (action === 'answer' && args.length === 3) {
    if (!answer(...args)) throw new Error('no such box')
    return `chose ${args[2]} (${args[1]})`
  }
  if (action === 'boxes') return [NOTIFICATIONS, 'com.apple.SecurityAgent', args[0] || SETTINGS].map((b) => `${b}:\n` + windows(b).map((w) => all(w).map((e) => `  ${value(e, 'AXRole')} ${words(e)}`).join('\n')).join('\n  --\n')).join('\n')
  throw new Error('usage: grant <service> <app> | answer <bundle ID> <words> <button>')
}
