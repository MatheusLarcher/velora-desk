import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:draggable_float_widget/draggable_float_widget.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../consts.dart';
import '../common.dart';
import '../common/widgets/overlay.dart';
import '../main.dart';
import 'model.dart';

class MessageKey {
  final String peerId;
  final int connId;
  bool get isOut => connId == ChatModel.clientModeID;

  MessageKey(this.peerId, this.connId);

  @override
  bool operator ==(other) {
    return other is MessageKey &&
        other.peerId == peerId &&
        other.isOut == isOut;
  }

  @override
  int get hashCode => peerId.hashCode ^ isOut.hashCode;
}

class MessageBody {
  ChatUser chatUser;
  List<ChatMessage> chatMessages;
  MessageBody(this.chatUser, this.chatMessages);

  void insert(ChatMessage cm) {
    chatMessages.insert(0, cm);
  }

  void clear() {
    chatMessages.clear();
  }
}

class ChatModel with ChangeNotifier {
  static final clientModeID = -1;

  OverlayEntry? chatIconOverlayEntry;
  OverlayEntry? chatWindowOverlayEntry;

  bool isConnManager = false;

  RxBool isWindowFocus = true.obs;
  BlockableOverlayState _blockableOverlayState = BlockableOverlayState();
  final Rx<VoiceCallStatus> _voiceCallStatus = Rx(VoiceCallStatus.notStarted);

  Rx<VoiceCallStatus> get voiceCallStatus => _voiceCallStatus;

  TextEditingController textController = TextEditingController();
  RxInt mobileUnreadSum = 0.obs;
  MessageKey? latestReceivedKey;

  Offset chatWindowPosition = Offset(20, 80);

  void setChatWindowPosition(Offset position) {
    chatWindowPosition = position;
    notifyListeners();
  }

  @override
  void dispose() {
    textController.dispose();
    super.dispose();
  }

  final ChatUser me = ChatUser(
    id: Uuid().v4().toString(),
    firstName: translate("Me"),
  );

  late final Map<MessageKey, MessageBody> _messages = {};

  MessageKey _currentKey = MessageKey('', -2); // -2 is invalid value
  late bool _isShowCMSidePage = false;

  Map<MessageKey, MessageBody> get messages => _messages;

  MessageKey get currentKey => _currentKey;

  bool get isShowCMSidePage => _isShowCMSidePage;

  void setOverlayState(BlockableOverlayState blockableOverlayState) {
    _blockableOverlayState = blockableOverlayState;

    _blockableOverlayState.addMiddleBlockedListener((v) {
      if (!v) {
        isWindowFocus.value = false;
        if (isWindowFocus.value) {
          isWindowFocus.toggle();
        }
      }
    });
  }

  final WeakReference<FFI> parent;

  late final SessionID sessionId;
  late FocusNode inputNode;

  ChatModel(this.parent) {
    sessionId = parent.target!.sessionId;
    inputNode = FocusNode(
      onKey: (_, event) {
        bool isShiftPressed = event.isKeyPressed(LogicalKeyboardKey.shiftLeft);
        bool isEnterPressed = event.isKeyPressed(LogicalKeyboardKey.enter);

        // don't send empty messages
        if (isEnterPressed && isEnterPressed && textController.text.isEmpty) {
          return KeyEventResult.handled;
        }

        if (isEnterPressed && !isShiftPressed) {
          final ChatMessage message = ChatMessage(
            text: textController.text,
            user: me,
            createdAt: DateTime.now(),
          );
          send(message);
          textController.clear();
          return KeyEventResult.handled;
        }

        return KeyEventResult.ignored;
      },
    );
  }

  ChatUser? get currentUser => _messages[_currentKey]?.chatUser;

  showChatIconOverlay({Offset offset = const Offset(200, 50)}) {
    if (chatIconOverlayEntry != null) {
      chatIconOverlayEntry!.remove();
    }
    // mobile check navigationBar
    final bar = navigationBarKey.currentWidget;
    if (bar != null) {
      if ((bar as BottomNavigationBar).currentIndex == 1) {
        return;
      }
    }

    final overlayState = _blockableOverlayState.state;
    if (overlayState == null) return;

    final overlay = OverlayEntry(builder: (context) {
      return DraggableFloatWidget(
        config: DraggableFloatWidgetBaseConfig(
          initPositionYInTop: false,
          initPositionYMarginBorder: 100,
          borderTopContainTopBar: true,
        ),
        child: FloatingActionButton(
          onPressed: () {
            if (chatWindowOverlayEntry == null) {
              showChatWindowOverlay();
            } else {
              hideChatWindowOverlay();
            }
          },
          backgroundColor: Theme.of(context).colorScheme.primary,
          child: SvgPicture.asset('assets/chat2.svg'),
        ),
      );
    });
    overlayState.insert(overlay);
    chatIconOverlayEntry = overlay;
  }

  hideChatIconOverlay() {
    if (chatIconOverlayEntry != null) {
      chatIconOverlayEntry!.remove();
      chatIconOverlayEntry = null;
    }
  }

  showChatWindowOverlay({Offset? chatInitPos}) {
    if (chatWindowOverlayEntry != null) return;
    isWindowFocus.value = true;
    _blockableOverlayState.setMiddleBlocked(true);

    final overlayState = _blockableOverlayState.state;
    if (overlayState == null) return;
    if (isMobile &&
        !gFFI.chatModel.currentKey.isOut && // not in remote page
        gFFI.chatModel.latestReceivedKey != null) {
      gFFI.chatModel.changeCurrentKey(gFFI.chatModel.latestReceivedKey!);
      gFFI.chatModel.mobileClearClientUnread(gFFI.chatModel.currentKey.connId);
    }
    final overlay = OverlayEntry(builder: (context) {
      return Listener(
          onPointerDown: (_) {
            if (!isWindowFocus.value) {
              isWindowFocus.value = true;
              _blockableOverlayState.setMiddleBlocked(true);
            }
          },
          child: DraggableChatWindow(
              position: chatInitPos ?? chatWindowPosition,
              width: 250,
              height: 350,
              chatModel: this));
    });
    overlayState.insert(overlay);
    chatWindowOverlayEntry = overlay;
    requestChatInputFocus();
  }

  hideChatWindowOverlay() {
    if (chatWindowOverlayEntry != null) {
      _blockableOverlayState.setMiddleBlocked(false);
      chatWindowOverlayEntry!.remove();
      chatWindowOverlayEntry = null;
      return;
    }
  }

  _isChatOverlayHide() =>
      ((!(isDesktop || isWebDesktop) && chatIconOverlayEntry == null) ||
          chatWindowOverlayEntry == null);

  toggleChatOverlay({Offset? chatInitPos}) {
    if (_isChatOverlayHide()) {
      gFFI.invokeMethod("enable_soft_keyboard", true);
      if (!(isDesktop || isWebDesktop)) {
        showChatIconOverlay();
      }
      showChatWindowOverlay(chatInitPos: chatInitPos);
    } else {
      hideChatIconOverlay();
      hideChatWindowOverlay();
    }
  }

  hideChatOverlay() {
    if (!_isChatOverlayHide()) {
      hideChatIconOverlay();
      hideChatWindowOverlay();
    }
  }

  showChatPage(MessageKey key) async {
    if (isDesktop) {
      if (isConnManager) {
        if (!_isShowCMSidePage) {
          await toggleCMChatPage(key);
        }
      } else {
        if (_isChatOverlayHide()) {
          await toggleChatOverlay();
        }
      }
    } else {
      if (key.connId == clientModeID) {
        if (_isChatOverlayHide()) {
          await toggleChatOverlay();
        }
      }
    }
  }

  toggleCMChatPage(MessageKey key) async {
    if (gFFI.chatModel.currentKey != key) {
      gFFI.chatModel.changeCurrentKey(key);
    }
    await toggleCMSidePage();
  }

  toggleCMFilePage() async {
    await toggleCMSidePage();
  }

  var _togglingCMSidePage = false; // protect order for await
  toggleCMSidePage() async {
    if (_togglingCMSidePage) return false;
    _togglingCMSidePage = true;
    if (_isShowCMSidePage) {
      _isShowCMSidePage = !_isShowCMSidePage;
      notifyListeners();
      await windowManager.show();
      await windowManager.setSizeAlignment(
          kConnectionManagerWindowSizeClosedChat, Alignment.topRight);
    } else {
      final currentSelectedTab =
          gFFI.serverModel.tabController.state.value.selectedTabInfo;
      final client = parent.target?.serverModel.clients.firstWhereOrNull(
          (client) => client.id.toString() == currentSelectedTab.key);
      if (client != null) {
        client.unreadChatMessageCount.value = 0;
      }
      requestChatInputFocus();
      await windowManager.show();
      await windowManager.setSizeAlignment(
          kConnectionManagerWindowSizeOpenChat, Alignment.topRight);
      _isShowCMSidePage = !_isShowCMSidePage;
      notifyListeners();
    }
    _togglingCMSidePage = false;
  }

  changeCurrentKey(MessageKey key) {
    updateConnIdOfKey(key);
    String? peerName;
    if (key.connId == clientModeID) {
      peerName = parent.target?.ffiModel.pi.username;
    } else {
      peerName = parent.target?.serverModel.clients
          .firstWhereOrNull((client) => client.peerId == key.peerId)
          ?.name;
    }
    if (!_messages.containsKey(key)) {
      final chatUser = ChatUser(
        id: key.peerId,
        firstName: peerName,
      );
      _messages[key] = MessageBody(chatUser, []);
    } else {
      if (peerName != null && peerName.isNotEmpty) {
        _messages[key]?.chatUser.firstName = peerName;
      }
    }
    _currentKey = key;
    notifyListeners();
    mobileClearClientUnread(key.connId);
  }

  receive(int id, String text) async {
    final session = parent.target;
    if (session == null) {
      debugPrint("Failed to receive msg, session state is null");
      return;
    }
    if (text.isEmpty) return;
    if (await _handleFileControl(id, text)) return;
    if (desktopType == DesktopType.cm) {
      await showCmWindow();
    }
    String? peerId;
    if (id == clientModeID) {
      peerId = session.id;
    } else {
      peerId = session.serverModel.clients
          .firstWhereOrNull((e) => e.id == id)
          ?.peerId;
    }
    if (peerId == null) {
      debugPrint("Failed to receive msg, peerId is null");
      return;
    }

    final messagekey = MessageKey(peerId, id);

    // mobile: first message show overlay icon
    if (!isDesktop && chatIconOverlayEntry == null) {
      showChatIconOverlay();
    }
    // show chat page
    await showChatPage(messagekey);
    late final ChatUser chatUser;
    if (id == clientModeID) {
      chatUser = ChatUser(
        firstName: session.ffiModel.pi.username,
        id: peerId,
      );

      if (isDesktop) {
        if (Get.isRegistered<DesktopTabController>()) {
          DesktopTabController tabController = Get.find<DesktopTabController>();
          var index = tabController.state.value.tabs
              .indexWhere((e) => e.key == session.id);
          final notSelected =
              index >= 0 && tabController.state.value.selected != index;
          // minisized: top and switch tab
          // not minisized: add count
          if (await WindowController.fromWindowId(stateGlobal.windowId)
              .isMinimized()) {
            windowOnTop(stateGlobal.windowId);
            if (notSelected) {
              tabController.jumpTo(index);
            }
          } else {
            if (notSelected) {
              UnreadChatCountState.find(peerId).value += 1;
            }
          }
        }
      }
    } else {
      final client = session.serverModel.clients
          .firstWhereOrNull((client) => client.id == id);
      if (client == null) {
        debugPrint("Failed to receive msg, client is null");
        return;
      }
      if (isDesktop) {
        windowOnTop(null);
        // disable auto jumpTo other tab when hasFocus, and mark unread message
        final currentSelectedTab =
            session.serverModel.tabController.state.value.selectedTabInfo;
        if (currentSelectedTab.key != id.toString() && inputNode.hasFocus) {
          client.unreadChatMessageCount.value += 1;
        } else {
          parent.target?.serverModel.jumpTo(id);
        }
      } else {
        if (HomePage.homeKey.currentState?.isChatPageCurrentTab != true ||
            _currentKey != messagekey) {
          client.unreadChatMessageCount.value += 1;
          mobileUpdateUnreadSum();
        }
      }
      chatUser = ChatUser(id: client.peerId, firstName: client.name);
    }
    insertMessage(messagekey,
        ChatMessage(text: text, user: chatUser, createdAt: DateTime.now()));
    if (id == clientModeID || _currentKey.peerId.isEmpty) {
      // client or invalid
      _currentKey = messagekey;
      mobileClearClientUnread(messagekey.connId);
    }
    latestReceivedKey = messagekey;
    notifyListeners();
  }

  // Velora: files sent through the chat of a session, both ways. The controlling side
  // runs the transfers: it uploads its own files and downloads the ones the controlled
  // side offers. Job ids are kept apart from the file manager's.
  static int _nextChatFileJob = 900000;
  final Map<int, _VeloraChatFile> _chatFileJobs = {};

  /// The open chat is a live session: the remote session window, or a connection to this
  /// device (session window on a PC, chat tab on a phone).
  bool get canSendFile {
    final ffi = parent.target;
    if (ffi == null) return false;
    if (_currentKey.connId == clientModeID) return true;
    if (!isConnManager && !isAndroid) return false;
    return ffi.serverModel.clients.any((c) =>
        c.id == _currentKey.connId && c.authorized && !c.disconnected);
  }

  /// Sends the Velora executable itself (Windows).
  bool get canShareApp => isWindows && canSendFile;

  void _addNote(MessageKey key, String text) {
    insertMessage(
        key, ChatMessage(text: text, user: me, createdAt: DateTime.now()));
    notifyListeners();
  }

  Future<void> pickAndSendFile() async {
    if (!canSendFile) return;
    final result = await FilePicker.platform.pickFiles(allowMultiple: false);
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    await sendFile(path);
  }

  Future<void> shareApp() async {
    if (!canShareApp) return;
    await sendFile(io.Platform.resolvedExecutable, app: true);
  }

  /// Sends a local file to the peer; it lands in that device's received-files folder.
  Future<void> sendFile(String path, {bool app = false}) async {
    if (!canSendFile) return;
    final key = _currentKey;
    final name = path.split(RegExp(r'[\\/]')).last;
    _addNote(key, 'Enviando o arquivo "$name"...');
    if (key.connId == clientModeID) {
      final id = _nextChatFileJob++;
      _chatFileJobs[id] = _VeloraChatFile(name, key, app: app);
      await bind.sessionSendFiles(
          sessionId: sessionId,
          actId: id,
          path: path,
          to: '${app ? kVeloraChatAppPrefix : kVeloraChatFilePrefix}$name',
          fileNum: 0,
          includeHidden: false,
          isRemote: false,
          isDir: false);
    } else {
      // Controlled side: offer the file; the peer downloads it and answers in the chat.
      var size = 0;
      try {
        size = await io.File(path).length();
      } catch (_) {}
      await bind.cmSendChat(
          connId: key.connId,
          msg: kVeloraChatControlOffer +
              jsonEncode({'path': path, 'name': name, 'size': size, 'app': app}));
    }
  }

  /// True for a chat event that carries a file event; it is handled here, not shown.
  Future<bool> _handleFileControl(int id, String text) async {
    if (!text.startsWith(kVeloraChatControlPrefix)) return false;
    final offer = text.startsWith(kVeloraChatControlOffer);
    final received = text.startsWith(kVeloraChatControlReceived);
    Map<String, dynamic>? data;
    try {
      data = jsonDecode(text.substring(offer
          ? kVeloraChatControlOffer.length
          : kVeloraChatControlReceived.length)) as Map<String, dynamic>;
    } catch (_) {}
    if (data == null) return true;
    if (offer && id == clientModeID) {
      await _downloadOffer(data);
    } else if (received && id != clientModeID) {
      final path = '${data['path'] ?? ''}';
      final name = '${data['name'] ?? ''}';
      final where = await _afterReceived(path, data['app'] == true);
      await receive(id, 'Arquivo "$name" recebido. $where');
    }
    return true;
  }

  Future<void> _downloadOffer(Map<String, dynamic> data) async {
    final token = '${data['token'] ?? ''}';
    final name = '${data['name'] ?? ''}'.trim();
    if (token.isEmpty || name.isEmpty) return;
    final target =
        await bind.mainGetCommon(key: 'velora-chat-file-target:$name');
    if (target.isEmpty) {
      await receive(clientModeID,
          'O outro lado enviou "$name", mas não foi possível salvar neste dispositivo.');
      bind.sessionSendChat(
          sessionId: sessionId,
          text: 'Não consegui salvar o arquivo "$name" aqui.');
      return;
    }
    final ffi = parent.target;
    if (ffi == null) return;
    final id = _nextChatFileJob++;
    _chatFileJobs[id] = _VeloraChatFile(name, MessageKey(ffi.id, clientModeID),
        incoming: true, localPath: target, app: data['app'] == true);
    await receive(clientModeID, 'Recebendo o arquivo "$name"...');
    await bind.sessionSendFiles(
        sessionId: sessionId,
        actId: id,
        path: '$kVeloraChatOfferPrefix$token',
        to: target,
        fileNum: 0,
        includeHidden: false,
        isRemote: true,
        isDir: false);
  }

  /// Makes a received file easy to find: on Android it goes to Downloads/Velora, on
  /// Windows a copy of the app opens the folder with it selected. Returns where it is.
  Future<String> _afterReceived(String path, bool app) async {
    if (isAndroid) {
      String? public;
      try {
        public = await platformFFI.invokeMethodWithResult<String>(
            'velora_publish_download', path);
      } catch (_) {}
      if (public != null && public.isNotEmpty) return 'Salvo em $public.';
    }
    if (isWindows && app) {
      // Give the writer a moment to release the file before Explorer selects it.
      Future.delayed(const Duration(milliseconds: 500),
          () => io.Process.run('explorer.exe', ['/select,', path]));
    }
    return 'Salvo em $path.';
  }

  bool isChatFileDirEvent(Map<String, dynamic> evt) {
    try {
      final id = (jsonDecode('${evt['value']}') as Map<String, dynamic>)['id'];
      return _chatFileJobs.containsKey(id);
    } catch (_) {
      return false;
    }
  }

  /// True when the job event belongs to a chat file, so the file manager ignores it.
  bool handleFileJobEvent(String name, Map<String, dynamic> evt) {
    final id = int.tryParse('${evt['id']}');
    if (id == null || !_chatFileJobs.containsKey(id)) return false;
    if (name == 'job_done') {
      final job = _chatFileJobs.remove(id)!;
      if (job.incoming) {
        _afterReceived(job.localPath, job.app).then((where) {
          _addNote(job.key, 'Arquivo "${job.name}" recebido. $where');
          showToast('Arquivo "${job.name}" recebido.');
        });
        bind.sessionSendChat(
            sessionId: sessionId, text: 'Recebi o arquivo "${job.name}".');
      } else {
        _addNote(job.key, 'Arquivo "${job.name}" enviado.');
        showToast('Arquivo "${job.name}" enviado.');
      }
    } else if (name == 'job_error') {
      final job = _chatFileJobs.remove(id)!;
      final msg = job.incoming
          ? 'Não foi possível receber "${job.name}": ${evt['err'] ?? 'erro desconhecido'}'
          : 'Não foi possível enviar "${job.name}": ${evt['err'] ?? 'erro desconhecido'}';
      _addNote(job.key, msg);
      showToast(msg);
      if (job.incoming) {
        bind.sessionSendChat(
            sessionId: sessionId,
            text: 'Não consegui receber o arquivo "${job.name}".');
      }
    }
    return true;
  }

  send(ChatMessage message) {
    String trimmedText = message.text.trim();
    if (trimmedText.isEmpty) {
      return;
    }
    message.text = trimmedText;
    insertMessage(_currentKey, message);
    if (_currentKey.connId == clientModeID && parent.target != null) {
      bind.sessionSendChat(sessionId: sessionId, text: message.text);
    } else {
      bind.cmSendChat(connId: _currentKey.connId, msg: message.text);
    }

    notifyListeners();
    inputNode.requestFocus();
  }

  insertMessage(MessageKey key, ChatMessage message) {
    updateConnIdOfKey(key);
    if (!_messages.containsKey(key)) {
      _messages[key] = MessageBody(message.user, []);
    }
    _messages[key]?.insert(message);
  }

  updateConnIdOfKey(MessageKey key) {
    if (_messages.keys
            .toList()
            .firstWhereOrNull((e) => e == key && e.connId != key.connId) !=
        null) {
      final value = _messages.remove(key);
      if (value != null) {
        _messages[key] = value;
      }
    }
    if (_currentKey == key || _currentKey.peerId.isEmpty) {
      _currentKey = key; // hash != assign
    }
  }

  void mobileUpdateUnreadSum() {
    if (!isMobile) return;
    var sum = 0;
    parent.target?.serverModel.clients
        .map((e) => sum += e.unreadChatMessageCount.value)
        .toList();
    Future.delayed(Duration.zero, () {
      mobileUnreadSum.value = sum;
    });
  }

  void mobileClearClientUnread(int id) {
    if (!isMobile) return;
    final client = parent.target?.serverModel.clients
        .firstWhereOrNull((client) => client.id == id);
    if (client != null) {
      Future.delayed(Duration.zero, () {
        client.unreadChatMessageCount.value = 0;
        mobileUpdateUnreadSum();
      });
    }
  }

  close() {
    hideChatIconOverlay();
    hideChatWindowOverlay();
    notifyListeners();
  }

  resetClientMode() {
    _messages[clientModeID]?.clear();
  }

  void requestChatInputFocus() {
    Timer(Duration(milliseconds: 100), () {
      if (inputNode.hasListeners && inputNode.canRequestFocus) {
        inputNode.requestFocus();
      }
    });
  }

  void onVoiceCallWaiting() {
    _voiceCallStatus.value = VoiceCallStatus.waitingForResponse;
  }

  void onVoiceCallStarted() {
    _voiceCallStatus.value = VoiceCallStatus.connected;
    if (isAndroid) {
      parent.target?.invokeMethod("on_voice_call_started");
    }
  }

  void onVoiceCallClosed(String reason) {
    _voiceCallStatus.value = VoiceCallStatus.notStarted;
    if (isAndroid) {
      // We can always invoke "on_voice_call_closed"
      // no matter if the `_voiceCallStatus` was `VoiceCallStatus.notStarted` or not.
      parent.target?.invokeMethod("on_voice_call_closed");
    }
  }

  void onVoiceCallIncoming() {
    if (isConnManager) {
      _voiceCallStatus.value = VoiceCallStatus.incoming;
    }
  }

  void closeVoiceCall() {
    bind.sessionCloseVoiceCall(sessionId: sessionId);
  }
}

class _VeloraChatFile {
  final String name;
  final MessageKey key;
  // A download of a file the peer offered (otherwise an upload).
  final bool incoming;
  final String localPath;
  final bool app;

  _VeloraChatFile(this.name, this.key,
      {this.incoming = false, this.localPath = '', this.app = false});
}

enum VoiceCallStatus {
  notStarted,
  waitingForResponse,
  connected,
  // Connection manager only.
  incoming
}
