/// What the agent may actually use right now.
///
/// The tool definitions live saved in code ([ToolRegistry]); this
/// snapshot says which of them are usable in this run, and the
/// run-context turn ([AgentService.runContextTurn]) carries that as
/// data. A tool whose permission is off, whose pairing is missing,
/// or whose guest is not ready is therefore never offered by
/// `listTools` — and [AgentService.executeTool] rejects it too.
/// The snapshot is computed fresh at the start of every agent run
/// ([AgentService.toolAvailability]) and never cached across runs;
/// [AgentService.executeTool] re-checks the same snapshot before
/// running anything (defense in depth).
class ToolAvailability {
  /// The accessibility service is enabled (tap / clickText / swipe /
  /// back / home / recents / dumpScreen / typeText / scroll).
  /// openApp / copyText / setAlarm / createReminder need no service
  /// and are always on.
  final bool accessibility;

  /// The phone is paired for wireless debugging (wirelessShell).
  /// wirelessStatus stays listed even when unpaired — it is read-only
  /// and tells the user how to pair.
  final bool wirelessPaired;

  /// The Linux guest is set up (guestShell / guestWrite / guestRead /
  /// guestList / guestShare / guestWriteDocx, plus guestDownload /
  /// guestSearch and backgroundShell when their toggles are on).
  final bool guestReady;

  /// The agent-memory toggle is on (remember).
  final bool memoryEnabled;

  /// The extra-guest-tools toggle is on (guestDownload, guestSearch).
  final bool extraGuestTools;

  /// The background-tasks toggle is on (backgroundShell).
  final bool backgroundTasks;

  /// The in-app browser is running: Chromium installed AND its
  /// DevTools endpoint answers (guestBrowserNavigate /
  /// guestBrowserClick / guestBrowserType / guestBrowserScroll /
  /// guestBrowserDump / guestBrowserBack / guestBrowserForward).
  final bool browserReady;

  /// Chromium is proven installed (the binary answered `--version`),
  /// whether or not it is running right now. Only used to word the
  /// run-context line honestly: a missing install is the one case
  /// where the model is sent to the Browser pane; a failed start of
  /// an installed Chromium is not.
  final bool browserInstalled;

  /// The model answering this run can actually take images: a loaded
  /// local vision model (GGUF with its mmproj, or a LiteRT model
  /// whose vision encoder loaded) or a vision cloud model, per the
  /// brain mode. False for the text-only LiteRT Gemma — the image
  /// option (guestBrowserScreenshot) is then never offered, never
  /// faked.
  final bool visionSupported;

  /// A LOCAL vision model is loaded right now (phase 4): the only
  /// eye allowed to read a phone screenshot. Separate from
  /// [visionSupported], which may be true through a cloud model —
  /// a phone screenshot never goes to the cloud. visionScreen is
  /// still listed without it, so the tool can answer honestly
  /// (screenshot captured, no local vision model) instead of the
  /// model inventing what is on screen.
  final bool localVisionReady;

  /// A usable opencode key is saved (opencode key, or an explicitly
  /// picked Groq model with a Groq key). Without one opencodeRun is
  /// never offered — a tool that can only fail with "no key" must
  /// not be selected by the model (live proof 2026-12-16: Qwen
  /// tried claudeRun with no Anthropic key and burned the run).
  final bool opencodeKeyReady;

  /// A usable Anthropic key is saved (claudeRun gate, same rule).
  final bool claudeKeyReady;

  const ToolAvailability({
    this.accessibility = false,
    this.wirelessPaired = false,
    this.guestReady = false,
    this.memoryEnabled = false,
    this.extraGuestTools = false,
    this.backgroundTasks = false,
    this.browserReady = false,
    this.browserInstalled = false,
    this.visionSupported = false,
    this.localVisionReady = false,
    this.opencodeKeyReady = false,
    this.claudeKeyReady = false,
  });

  /// Every tool available — for tests and for the "unknown tool"
  /// message when the caller does not pass a snapshot.
  factory ToolAvailability.all() => const ToolAvailability(
        accessibility: true,
        wirelessPaired: true,
        guestReady: true,
        memoryEnabled: true,
        extraGuestTools: true,
        backgroundTasks: true,
        browserReady: true,
        browserInstalled: true,
        visionSupported: true,
        localVisionReady: true,
        opencodeKeyReady: true,
        claudeKeyReady: true,
      );

  /// The tool names the model may call, in prompt order. Used for the
  /// "Unknown tool" message so it never names a hidden tool.
  /// `listTools` is always first and `now` (read-only clock) is always
  /// on: they are how the model discovers the rest and answers a
  /// time question without a shell.
  List<String> get toolNames {
    // webSearch/webFetch run in the app over HTTPS: always on, so a
    // fresh user can research before guest/Chromium setup.
    final names = <String>['listTools', 'now', 'webSearch', 'webFetch'];
    if (accessibility) {
      names.addAll([
        'tap',
        'clickText',
  'findAndTap',
        'swipe',
        'back',
        'home',
        'recents',
        'dumpScreen',
        'visionScreen',
        'typeText',
        'prepareMessage',
        'scroll',
      ]);
    }
    // No accessibility service needed: intents and clipboard.
    names.addAll(['openApp', 'copyText', 'setAlarm', 'createReminder']);
    names.add('wirelessStatus');
    if (wirelessPaired) names.add('wirelessShell');
    if (guestReady) {
      names.addAll([
        'guestShell',
        'guestWrite',
        'guestRead',
        'guestList',
        'guestShare',
        'guestWriteDocx',
      ]);
    }
    // Native browser: a real WebView in the app, no guest/Chromium
    // setup — always on, exactly like webSearch/webFetch.
    names.addAll([
      'browserOpen',
      'browserRead',
      'browserClick',
      'browserType',
      'browserScroll',
      'browserBack',
      'browserForward',
      'browserTab',
    ]);
    if (browserReady) {
      names.addAll([
        'guestBrowserNavigate',
        'guestBrowserClick',
        'guestBrowserType',
        'guestBrowserScroll',
        'guestBrowserDump',
        'guestBrowserBack',
        'guestBrowserForward',
      ]);
      // The screenshot is a second option for vision models only:
      // a text-only model must never be told it exists.
      if (visionSupported) names.add('guestBrowserScreenshot');
    }
    if (memoryEnabled) names.add('remember');
    if (guestReady && extraGuestTools) {
      names.addAll(['guestDownload', 'guestSearch']);
    }
    if (guestReady && backgroundTasks) names.add('backgroundShell');
    if (guestReady && opencodeKeyReady) names.add('opencodeRun');
    if (guestReady && claudeKeyReady) names.add('claudeRun');
    return names;
  }
}
