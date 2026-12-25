// =============================================================================
// شاشة المساعد الذكي — YAseen ERP
// =============================================================================
// مبدأ التصميم:
//   • المحادثة لا تحتاج اتصالاً لتُفتح؛ تُظهر الحالة وتسمح بالمتابعة يدوياً.
//   • المسودة تُعرَض كبطاقة قابلة للمراجعة، ولا تُرحَّل تلقائياً أبداً.
//   • النموذج قابل للتبديل من أعلى الشاشة، ويُبنى ديناميكياً من الخادم.
//   • السجل يُحفَظ محلياً على الجهاز ويُستعاد عند فتح الشاشة.
//   • نافذة المساعد للمحادثة والتحليل والذكاء الاصطناعي **فقط**: لا أدوات
//     نشاط ولا كشوف حساب. مكان «قالب النشاط» هو الإعدادات ← قالب النشاط،
//     ومكان «كشف الحساب عبر واتساب» هو شاشة العملاء/كشف الحساب.
// =============================================================================

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../data/models/ai/ai_models.dart';
import '../../../services/ai_draft_bridge.dart';
import '../../../services/ai_service.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/app_dimensions.dart';
import '../../../theme/app_text_styles.dart';
import '../../../utils/money_utils.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_toast.dart';

class AiChatScreen extends StatefulWidget {
  const AiChatScreen({super.key});

  @override
  State<AiChatScreen> createState() => _AiChatScreenState();
}

class _AiChatScreenState extends State<AiChatScreen> {
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();
  final _focusNode = FocusNode();

  AiStatus _status = AiStatus.initial;
  AiSettings _settings = const AiSettings();
  List<AiModel> _models = const [];
  String? _selectedModel;

  final List<AiChatMessage> _messages = [];
  final List<AiConversation> _conversations = [];
  String? _activeConversationId;

  bool _sending = false;
  bool _initialLoading = true;
  bool _showHistoryPanel = false;

  /// إشارة إيقاف الطلب الجاري. غير فارغة فقط أثناء `_sending`، فتُلغي
  /// طلب Dio فوراً بدل انتظار مهلة الخادم الطويلة.
  CancelToken? _cancelToken;

  /// المستخدم تدرّج للأعلى لقراءة رد سابق: نتوقّف عن السحب القسري إلى
  /// الأسفل ونُظهر زر «عودة إلى الأسفل».
  bool _userScrolledUp = false;

  /// الأوامر السريعة المحلية — تُعبّئ حقل الإدخال ولا تُرسل من تلقاء نفسها.
  ///
  /// الخادم لا يوفّر نقطة نهاية لأوامر المساعد الجاهزة: `GET /ai/presets`
  /// يُرجع قوالب إعدادات النشاط (تجاري/خدمي/طبي/زراعي)، لا عبارات محادثة.
  /// لذلك يبقى هذا القاموس بديلاً محلياً آمناً لا يعتمد على الشبكة.
  static const List<_QuickCommand> _quickCommands = [
    _QuickCommand(
      icon: Icons.receipt_long_outlined,
      label: 'مسودة فاتورة بيع',
      prompt: 'أنشئ مسودة فاتورة بيع للعميل … تتضمن الأصناف والكميات والأسعار.',
    ),
    _QuickCommand(
      icon: Icons.shopping_cart_outlined,
      label: 'مسودة فاتورة شراء',
      prompt: 'أنشئ مسودة فاتورة شراء من المورد … تتضمن الأصناف والكميات.',
    ),
    _QuickCommand(
      icon: Icons.menu_book_outlined,
      label: 'مسودة قيد يومية',
      prompt: 'أنشئ مسودة قيد يومية متوازن: من ح/ … إلى ح/ … بمبلغ …',
    ),
    _QuickCommand(
      icon: Icons.help_outline,
      label: 'اشرح سجلاً',
      prompt: 'اشرح لي فاتورة/قيداً بلغة مبسّطة: ماذا يعني هذا الرقم؟',
    ),
    _QuickCommand(
      icon: Icons.insights_outlined,
      label: 'تحليل الفروقات',
      prompt: 'اشرح الفرق بين القيمة الدفترية والقيمة الفعلية للمخزون.',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _bootstrap();
  }

  @override
  void dispose() {
    // إلغاء أي طلب معلّق كي لا يستمر Dio في العمل بعد إغلاق الشاشة.
    _cancelToken?.cancel('disposed');
    _cancelToken = null;
    _scrollController.removeListener(_onScroll);
    _inputController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// يرصد تمركز المستخدم بعيداً عن الذيل كي لا يفقده السحب التلقائي.
  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final distanceFromBottom = position.maxScrollExtent - position.pixels;
    // هامش 80 بكسل: أقل من ذلك يُعدّ «عند الذيل» ولا يستدعي إظهار الزر.
    final up = distanceFromBottom > 80;
    if (up != _userScrolledUp) {
      setState(() => _userScrolledUp = up);
    }
  }

  // ===========================================================================
  // التهيئة
  // ===========================================================================

  Future<void> _bootstrap() async {
    final results = await Future.wait<dynamic>([
      AiService.instance.status(),
      AiService.instance.settingsModel(),
      AiService.instance.loadConversations(),
      AiService.instance.loadActiveConversationId(),
    ]);

    if (!mounted) return;
    final status = results[0] as AiStatus;
    final settings = results[1] as AiSettings;
    final conversations = results[2] as List<AiConversation>;
    final lastActiveId = results[3] as String?;

    // استعادة المحادثة التي كانت مفتوحة آخر مرة، حتى لا يبدأ المساعد
    // محادثة جديدة فور مغادرة الشاشة والعودة إليها.
    AiConversation? restored;
    if (lastActiveId != null) {
      for (final c in conversations) {
        if (c.id == lastActiveId) {
          restored = c;
          break;
        }
      }
    }
    restored ??= conversations.isNotEmpty ? conversations.first : null;

    setState(() {
      _status = status;
      _settings = settings;
      _conversations
        ..clear()
        ..addAll(conversations);
      if (restored != null) {
        _activeConversationId = restored.id;
        _messages
          ..clear()
          ..addAll(restored.messages);
      }
      _initialLoading = false;
    });

    // `_scrollToBottom` يُجدول بنفسه إطاراً لاحقاً، فلا داعي لالتفاف مزدوج
    // حوله (كان هنا `addPostFrameCallback` إضافي يكرّر نفس العمل).
    if (restored != null && restored.messages.isNotEmpty) {
      _scrollToBottom();
    }

    if (status.connected) {
      // `_refreshModels` يُحدّث الحالة بنفسه ويتحقّق من `mounted` قبلها،
      // لكنه يُنتظَر هنا فيُنهي `_bootstrap` بعد احتمال إغلاق الشاشة.
      await _refreshModels();
    }
  }

  Future<void> _refreshModels() async {
    final models = await AiService.instance.models(
      includePaid: !_settings.freeModelsOnly,
    );
    if (!mounted) return;
    setState(() {
      _models = models;
      final preferred = _settings.defaultModel;
      if (preferred.isNotEmpty &&
          models.any((m) => m.qualifiedId == preferred || m.modelId == preferred)) {
        _selectedModel = models
            .firstWhere((m) => m.qualifiedId == preferred || m.modelId == preferred)
            .qualifiedId;
      } else if (models.isNotEmpty) {
        _selectedModel ??= models.first.qualifiedId;
      }
    });
  }

  Future<void> _checkStatus() async {
    setState(() => _status = _status.copyWith(checking: true));
    final status = await AiService.instance.status();
    if (!mounted) return;
    setState(() => _status = status);
    if (status.connected) await _refreshModels();
  }

  Future<void> _connect() async {
    setState(() => _status = _status.copyWith(checking: true));
    // نُمرّر المسار المحفوظ صراحةً إن وُجد: اختاره المستخدم بنفسه، فلا يجوز
    // أن يستبدله الاكتشاف التلقائي بمسار آخر. إن كان المسار معطوباً يفشل
    // الخادم سريعاً بسببه العربي بدل أن يتجاهله بصمت.
    final saved = _settings.binaryPath.trim();
    final status = await AiService.instance
        .connect(manualPath: saved.isEmpty ? null : saved);
    if (!mounted) return;
    setState(() => _status = status);
    if (status.connected) {
      await _refreshModels();
      if (!mounted) return;
      AppToast.success(context, 'تم الاتصال بالمساعد الذكي بنجاح');
    } else {
      // الخادم يُرجع سبباً عربياً دقيقاً؛ نعرضه كما هو بدل نصّ عام.
      final reason = status.errorMessageAr.trim();
      AppToast.warning(
        context,
        'تعذّر الاتصال بالمساعد الذكي',
        details: reason.isEmpty
            ? 'تأكّد من تثبيت OpenCode، أو اختر ملف opencode.cmd يدوياً '
                'من إعدادات المساعد.'
            : reason,
      );
    }
  }

  // ===========================================================================
  // الإرسال
  // ===========================================================================

  Future<void> _send({String? preset}) async {
    final text = (preset ?? _inputController.text).trim();
    if (text.isEmpty || _sending) return;
    if (!_status.connected) {
      AppToast.info(context, 'المساعد غير متصل. اضغط «اتصال» أولاً.');
      return;
    }

    final userMessage = AiChatMessage(role: 'user', content: text);
    final token = CancelToken();
    setState(() {
      _messages.add(userMessage);
      _sending = true;
      _cancelToken = token;
      _inputController.clear();
    });
    // طلب المستخدم نفسه: يُمرَّر `force` كي يراه ولو كان يقرأ الأعلى.
    _scrollToBottom(force: true);

    // حدّ السجل يأتي من إعدادات الخادم (`ai_max_history`) لا من رقم ثابت،
    // كي يحترم ما يضبطه المستخدم من شاشة الإعدادات.
    final limit = _settings.maxHistory;
    final history = (limit > 0 && _messages.length > 1)
        ? _messages.sublist(0, _messages.length - 1).take(limit).toList()
        : <AiChatMessage>[];

    final reply = await AiService.instance.chat(
      message: text,
      history: history,
      modelId: _selectedModel,
      wantDraft: _settings.draftOnlyMode,
      shareContext: _settings.shareCustomers ||
          _settings.shareItems ||
          _settings.shareAccounts ||
          _settings.shareBalances,
      cancelToken: token,
    );

    if (!mounted) return;
    setState(() {
      _messages.add(AiChatMessage(
        role: 'assistant',
        content: reply.explanationAr,
        draft: reply.draft,
        intent: reply.intent,
        warnings: reply.warnings,
        modelId: reply.modelId,
        providerId: reply.providerId,
        latencyMs: reply.latencyMs,
        contextNoteAr: reply.contextNoteAr,
        stopped: reply.cancelled,
        // فشل حقيقي: رد بلا مسودة وبلا تحذير «إيقاف» وبلا محتوى كافٍ.
        failed: !reply.cancelled &&
            !reply.hasDraft &&
            reply.explanationAr.trim().isEmpty,
      ));
      _sending = false;
      _cancelToken = null;
    });
    _scrollToBottom();
    _persistConversation();
  }

  /// إيقاف الطلب الجاري فوراً وإعادة تفعيل حقل الإدخال.
  void _stopSending() {
    final token = _cancelToken;
    if (token == null || token.isCancelled) return;
    token.cancel('user_stopped');
    // لا نُطفئ `_sending` هنا: `_send` سيستقبل الإلغاء ويعيد الحالة في مكان
    // واحد، فلا تبقى الشاشة في حال «إيقاف» نصف مكتملة.
  }

  void _scrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      // إن كان المستخدم يقرأ رداً سابقاً في الأعلى لا نخطف موضعه؛ يظهر
      // له زر «عودة إلى الأسفل» بدل ذلك. الرسائل التي يكتبها هو (force)
      // تستثنى كي يرى طلبه الجديد مباشرة.
      if (!force && _userScrolledUp) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
    });
  }

  /// قفزة فورية إلى الذيل بطلب صريح من المستخدم.
  void _jumpToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    if (_userScrolledUp) setState(() => _userScrolledUp = false);
  }

  // ===========================================================================
  // سجل المحادثات
  // ===========================================================================

  void _newConversation() {
    setState(() {
      _messages.clear();
      _activeConversationId = null;
      _showHistoryPanel = false;
    });
    // «محادثة جديدة» صريحة: لا تُستعاد المحادثة السابقة عند العودة.
    AiService.instance.saveActiveConversationId(null);
  }

  void _persistConversation() {
    if (_messages.isEmpty) return;
    final id = _activeConversationId ??
        DateTime.now().microsecondsSinceEpoch.toString();
    _activeConversationId = id;
    final firstUser = _messages.firstWhere(
      (m) => m.isUser,
      orElse: () => _messages.first,
    );
    final title = firstUser.content.length > 40
        ? '${firstUser.content.substring(0, 40)}…'
        : firstUser.content;

    final index = _conversations.indexWhere((c) => c.id == id);
    if (index >= 0) {
      _conversations[index]
        ..title = title
        ..messages.clear()
        ..messages.addAll(_messages)
        ..updatedAt = DateTime.now();
    } else {
      _conversations.insert(
        0,
        AiConversation(
          id: id,
          title: title,
          messages: List<AiChatMessage>.from(_messages),
        ),
      );
    }
    AiService.instance.saveConversations(_conversations);
    AiService.instance.saveActiveConversationId(_activeConversationId);
  }

  void _openConversation(AiConversation conversation) {
    setState(() {
      _messages
        ..clear()
        ..addAll(conversation.messages);
      _activeConversationId = conversation.id;
      _showHistoryPanel = false;
    });
    AiService.instance.saveActiveConversationId(conversation.id);
    _scrollToBottom();
  }

  Future<void> _deleteConversation(AiConversation conversation) async {
    final wasActive = _activeConversationId == conversation.id;
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'حذف المحادثة',
      message: 'سيتم حذف هذه المحادثة من هذا الجهاز نهائياً.\n'
          '«${conversation.title}»',
      confirmLabel: 'حذف المحادثة',
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _conversations.removeWhere((c) => c.id == conversation.id);
      if (wasActive) {
        _activeConversationId = null;
        _messages.clear();
      }
    });
    await AiService.instance.saveConversations(_conversations);
    if (wasActive) {
      await AiService.instance.saveActiveConversationId(null);
    }
    if (!mounted) return;
    AppToast.success(context, 'حُذفت المحادثة');
  }

  /// مسح كل سجل المحادثات المحلي بعد تأكيد صريح.
  Future<void> _clearAllConversations() async {
    if (_conversations.isEmpty) return;
    final confirmed = await AppDialog.confirmDelete(
      context,
      title: 'مسح كل المحادثات',
      message: 'سيتم مسح ${_conversations.length} محادثة محفوظة على هذا الجهاز، '
          'بما فيها المحادثة المفتوحة حالياً. لا يمكن التراجع.',
      confirmLabel: 'مسح الكل',
    );
    if (confirmed != true || !mounted) return;

    await AiService.instance.clearConversations();
    if (!mounted) return;
    setState(() {
      _conversations.clear();
      _messages.clear();
      _activeConversationId = null;
      _showHistoryPanel = false;
    });
    AppToast.success(context, 'مُسح سجل المحادثات');
  }

  // ===========================================================================
  // فتح المسودة في الشاشة المختصة
  // ===========================================================================

  void _openDraftAsReview(AiDraft draft) {
    AiDraftBridge.instance.push(draft);
    if (draft.isJournal) {
      context.go('/journal-entries/create');
    } else {
      // فواتير البيع والشراء تستخدم نفس شاشة الإنشاء في هذا النظام.
      context.go('/invoices/create');
    }
  }

  void _editRequest(AiDraft draft) {
    final seed = StringBuffer('عدّل الطلب: ');
    if (draft.partyName.isNotEmpty) {
      seed.write('الطرف «${draft.partyName}» ');
    }
    if (draft.amountTotal > 0) {
      seed.write('بمبلغ ${formatMoney(draft.amountTotal)} ${draft.currency} ');
    }
    if (draft.lines.isNotEmpty) {
      seed.write('— البنود: ');
      seed.write(
        draft.lines
            .map((l) => '${l.productName} × ${formatMoney(l.quantity)}')
            .join(', '),
      );
    }
    setState(() {
      _inputController.text = seed.toString();
      _inputController.selection = TextSelection.fromPosition(
        TextPosition(offset: _inputController.text.length),
      );
    });
    _focusNode.requestFocus();
  }

  /// الأمر السريع يُعبّئ حقل الإدخال (لا يُرسل فوراً) كي يراجعه المستخدم
  /// ويستبدل النقاط «…» ببياناته الفعلية قبل الإرسال.
  void _fillComposer(String prompt) {
    _inputController.text = prompt;
    _inputController.selection = TextSelection.fromPosition(
      TextPosition(offset: _inputController.text.length),
    );
    _focusNode.requestFocus();
  }

  Future<void> _copyText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppToast.success(context, 'تم نسخ النص');
  }

  // ===========================================================================
  // البناء
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    final surface = AppColors.surfaceFor(context);
    return Scaffold(
      backgroundColor: AppColors.scaffoldFor(context),
      appBar: AppBar(
        backgroundColor: surface,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 16,
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            Icon(
              Icons.auto_awesome,
              size: 22,
              color: AppColors.primaryTextFor(context),
            ),
            const SizedBox(width: AppDimens.s2),
            Text(
              'المساعد الذكي',
              style: AppTextStyles.titleSmallFor(context).copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: AppColors.textFor(context),
              ),
            ),
            const SizedBox(width: AppDimens.s3),
            _ConnectionChip(status: _status, onTap: _checkStatus),
          ],
        ),
        actions: [
          _buildModelSwitcher(context),
          const SizedBox(width: AppDimens.s2),
          // لا أدوات نشاط ولا كشوف حساب هنا: هذه نافذة المحادثة والتحليل
          // والذكاء الاصطناعي فقط. «قالب النشاط» من الإعدادات ← قالب النشاط،
          // و«كشف الحساب عبر واتساب» من شاشة العملاء أو كشف الحساب.
          IconButton(
            tooltip: 'محادثة جديدة',
            onPressed: _newConversation,
            icon: const Icon(Icons.add_comment_outlined),
            color: AppColors.textFor(context),
          ),
          IconButton(
            tooltip: 'السجل المحفوظ',
            onPressed: () =>
                setState(() => _showHistoryPanel = !_showHistoryPanel),
            icon: Icon(
              _showHistoryPanel ? Icons.history_toggle_off : Icons.history,
            ),
            color: AppColors.textFor(context),
          ),
          const SizedBox(width: AppDimens.s2),
        ],
      ),
      body: _initialLoading
          ? const Center(child: CircularProgressIndicator())
          : Row(
              children: [
                if (_showHistoryPanel) ...[
                  SizedBox(
                    width: _historyPanelWidth,
                    child: _HistoryPanel(
                      conversations: _conversations,
                      activeId: _activeConversationId,
                      onOpen: _openConversation,
                      onDelete: _deleteConversation,
                      onClearAll: _clearAllConversations,
                      onClose: () =>
                          setState(() => _showHistoryPanel = false),
                    ),
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  child: Column(
                    children: [
                      if (!_status.connected) _buildOfflineBanner(context),
                      Expanded(
                        child: _messages.isEmpty
                            ? _buildWelcome(context)
                            : _buildMessageList(context),
                      ),
                      _buildQuickCommands(context),
                      _buildComposer(context),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  /// مبدّل النموذج، مع بديل واضح عندما لا تصل قائمة النماذج.
  ///
  /// حالتان مختلفتان تماماً: القائمة لم تُجلب بعد (`_models` فارغة
  /// والمساعد متصل) أو المساعد غير متصل. في الحالتين لا يُعرض
  /// `DropdownButton` فارغ يوهم المستخدم بخلل — يُعرض زر حالة صريح.
  Widget _buildModelSwitcher(BuildContext context) {
    final models = _models;
    if (models.isEmpty) {
      final offline = !_status.connected;
      final label = offline ? 'بلا نموذج' : 'جارٍ الجلب…';
      return Tooltip(
        message: offline
            ? 'لا نماذج متاحة — اضغط «اتصال» أعلى الشاشة'
            : 'يتم جلب النماذج المتاحة من المساعد',
        child: Container(
          height: AppDimens.inputHeight,
          padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
          decoration: BoxDecoration(
            color: AppColors.surfaceFor(context),
            borderRadius: BorderRadius.circular(AppDimens.radiusInput),
            border: Border.all(color: AppColors.borderFor(context)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                offline ? Icons.link_off : Icons.hourglass_empty,
                size: 14,
                color: offline
                    ? AppColors.dangerFor(context)
                    : AppColors.textMutedFor(context),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: AppTextStyles.bodySmallFor(context).copyWith(
                  color: AppColors.textMutedFor(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final selected = models.where((m) => m.qualifiedId == _selectedModel);
    final current = selected.isEmpty ? null : selected.first;
    return Container(
      height: AppDimens.inputHeight,
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: current?.qualifiedId ?? models.first.qualifiedId,
          isDense: true,
          icon: Icon(
            Icons.expand_more,
            size: 18,
            color: AppColors.textMutedFor(context),
          ),
          style: AppTextStyles.bodySmallFor(context).copyWith(
            color: AppColors.textFor(context),
            fontWeight: FontWeight.w600,
          ),
          dropdownColor: AppColors.surfaceFor(context),
          // معرّفات النماذج لاتينية: تُعزل LTR داخل الواجهة العربية.
          selectedItemBuilder: (ctx) => models
              .map(
                (m) => Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    m.modelId,
                    textDirection: TextDirection.ltr,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      color: AppColors.textFor(context),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              )
              .toList(),
          items: models
              .map(
                (m) => DropdownMenuItem<String>(
                  value: m.qualifiedId,
                  child: Tooltip(
                    message: m.subtitleAr,
                    waitDuration: const Duration(milliseconds: 500),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          // ثلاث درجات من الخادم: محلي (على الجهاز) ← مجاني
                          // ← مدفوع. لا قائمة أسماء مجمّدة في الواجهة.
                          m.isLocal
                              ? Icons.computer_outlined
                              : (m.isFree
                                  ? Icons.lock_open
                                  : Icons.workspace_premium),
                          size: 14,
                          color: m.isLocal || m.isFree
                              ? AppColors.successFor(context)
                              : AppColors.warningFor(context),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          m.modelId,
                          textDirection: TextDirection.ltr,
                        ),
                      ],
                    ),
                  ),
                ),
              )
              .toList(),
          onChanged: (value) => setState(() => _selectedModel = value),
        ),
      ),
    );
  }

  Widget _buildOfflineBanner(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(
        AppDimens.s4,
        AppDimens.s3,
        AppDimens.s4,
        0,
      ),
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.warningFor(context).withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(
          color: AppColors.warningFor(context).withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline,
            size: 20,
            color: AppColors.warningFor(context),
          ),
          const SizedBox(width: AppDimens.s3),
          Expanded(
            child: Text(
              _status.errorMessageAr.isEmpty
                  ? 'المساعد الذكي غير متصل. نظام YAseen ERP يعمل بشكل طبيعي — يمكنك المتابعة يدوياً.'
                  : _status.errorMessageAr,
              style: AppTextStyles.bodySmallFor(context).copyWith(
                color: AppColors.textFor(context),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s2),
          TextButton.icon(
            onPressed: _connect,
            icon: const Icon(Icons.link, size: 16),
            label: const Text('اتصال'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.primaryFor(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWelcome(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppDimens.s5),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.auto_awesome,
              size: 56,
              color: AppColors.primaryTextFor(context).withValues(alpha: 0.85),
            ),
            const SizedBox(height: AppDimens.s4),
            Text(
              'كيف أساعدك اليوم؟',
              style: AppTextStyles.headlineSmallFor(context).copyWith(
                color: AppColors.textFor(context),
              ),
            ),
            const SizedBox(height: AppDimens.s2),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Text(
                'اطلب فاتورة أو قيداً بلغة عادية، وسأجهّز لك مسودة مرتّبة بأرقام '
                'حقيقية من دفترك. لا شيء يُرحَّل تلقائياً — أنت من يعتمد الحفظ.',
                textAlign: TextAlign.center,
                style: AppTextStyles.bodySmallFor(context).copyWith(
                  color: AppColors.textMutedFor(context),
                  height: 1.7,
                ),
              ),
            ),
            const SizedBox(height: AppDimens.s5),
            Wrap(
              spacing: AppDimens.s3,
              runSpacing: AppDimens.s3,
              alignment: WrapAlignment.center,
              children: _quickCommands
                  .map(
                    (c) => OutlinedButton.icon(
                      // الأمر السريع يُعبّئ الحقل ولا يُرسل من تلقاء نفسه،
                      // كي يراجع المستخدم النص ويعدّله قبل الإرسال.
                      onPressed: () => _fillComposer(c.prompt),
                      icon: Icon(
                        c.icon,
                        size: 18,
                        color: AppColors.primaryFor(context),
                      ),
                      label: Text(c.label),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textFor(context),
                        side: BorderSide(color: AppColors.borderFor(context)),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusInput),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageList(BuildContext context) {
    return Stack(
      children: [
        ListView.builder(
          controller: _scrollController,
          // مساحة سفلية إضافية كي لا يغطّي زر «عودة إلى الأسفل» آخر رسالة.
          padding: const EdgeInsets.fromLTRB(
            AppDimens.s4,
            AppDimens.s4,
            AppDimens.s4,
            AppDimens.s5,
          ),
          itemCount: _messages.length + (_sending ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _messages.length) {
              return const _ThinkingBubble();
            }
            final message = _messages[index];
            return _MessageBubble(
              message: message,
              onCopy: () => _copyText(message.content),
              onOpenDraft: _openDraftAsReview,
              onEditRequest: _editRequest,
            );
          },
        ),
        // التمرير للأعلى حرّ تماماً ولا يُخطَف؛ هذا الزر يعيد المستخدم
        // إلى الذيل حين يريد، بدل السحب القسري أثناء وصول رد جديد.
        if (_userScrolledUp)
          PositionedDirectional(
            end: AppDimens.s4,
            bottom: AppDimens.s4,
            child: _ScrollToBottomButton(onTap: _jumpToBottom),
          ),
      ],
    );
  }

  Widget _buildQuickCommands(BuildContext context) {
    if (_messages.isEmpty) return const SizedBox.shrink();
    return Container(
      height: 46,
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: AppColors.borderFor(context)),
        ),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppDimens.s4),
        children: _quickCommands
            .map(
              (c) => Padding(
                padding: const EdgeInsetsDirectional.only(start: AppDimens.s2),
                child: TextButton.icon(
                  onPressed: _sending ? null : () => _fillComposer(c.prompt),
                  icon: Icon(c.icon, size: 16),
                  label: Text(c.label),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primaryFor(context),
                    textStyle: AppTextStyles.bodySmallFor(context).copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _buildComposer(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.s4),
      decoration: BoxDecoration(
        color: AppColors.surfaceFor(context),
        border: Border(top: BorderSide(color: AppColors.borderFor(context))),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: CallbackShortcuts(
              // Shift+Enter يُدخل سطراً جديداً، وEnter وحده يُرسل.
              bindings: {
                const SingleActivator(LogicalKeyboardKey.enter, shift: true):
                    _insertNewline,
                const SingleActivator(
                  LogicalKeyboardKey.numpadEnter,
                  shift: true,
                ): _insertNewline,
              },
              child: TextField(
                controller: _inputController,
                focusNode: _focusNode,
                minLines: 1,
                maxLines: 5,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                style: AppTextStyles.bodyMediumFor(context).copyWith(
                  color: AppColors.fieldTextFor(context),
                ),
                decoration: InputDecoration(
                  hintText:
                      'اكتب طلبك… مثال: فاتورة بيع للعميل أبو غضب بمبلغ 500 دولار',
                  hintStyle: AppTextStyles.bodySmallFor(context).copyWith(
                    color: AppColors.textMutedFor(context),
                  ),
                  filled: true,
                  fillColor: AppColors.scaffoldFor(context),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.s4,
                    vertical: AppDimens.s3,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                    borderSide: BorderSide(color: AppColors.borderFor(context)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                    borderSide: BorderSide(color: AppColors.borderFor(context)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                    borderSide: BorderSide(
                      color: AppColors.primaryTextFor(context),
                      width: 1.6,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppDimens.s3),
          SizedBox(
            height: AppDimens.inputHeight,
            // أثناء الإرسال يتحوّل الزر إلى «إيقاف» فعّال يُلغي الطلب
            // فوراً ويعيد تفعيل الحقل، بدل زر معطّل يترك المستخدم ينتظر.
            child: _sending
                ? ElevatedButton.icon(
                    onPressed: _stopSending,
                    icon: const Icon(Icons.stop_circle_outlined, size: 18),
                    label: const Text('إيقاف'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.dangerFor(context),
                      foregroundColor: _inkOnDangerFill(context),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppDimens.radiusInput),
                      ),
                      elevation: 0,
                    ),
                  )
                : ElevatedButton.icon(
                    onPressed: () => _send(),
                    icon: const Icon(Icons.send, size: 18),
                    label: const Text('إرسال'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primaryFor(context),
                      // الأساسي أزرق داكن في الوضعين، فنصّه الأبيض هو الصحيح
                      // (5.6:1 فاتح، 4.7:1 داكن) — بخلاف تعبئة الخطر الفاتحة.
                      foregroundColor: AppColors.textOnPrimary,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppDimens.radiusInput),
                      ),
                      elevation: 0,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// يُدخل سطراً جديداً داخل حقل الطلب (Shift+Enter).
  void _insertNewline() {
    final value = _inputController.value;
    final selection = value.selection;
    if (!selection.isValid) return;
    final text = value.text.replaceRange(
      selection.start,
      selection.end,
      '\n',
    );
    _inputController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: selection.start + 1),
    );
  }
}

// =============================================================================
// عناصر العرض
// =============================================================================

class _QuickCommand {
  const _QuickCommand({
    required this.icon,
    required this.label,
    required this.prompt,
  });

  final IconData icon;
  final String label;
  final String prompt;
}

class _ConnectionChip extends StatelessWidget {
  const _ConnectionChip({required this.status, required this.onTap});

  final AiStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color color;
    final IconData icon;
    if (status.checking) {
      color = AppColors.warningFor(context);
      icon = Icons.sync;
    } else if (status.connected) {
      color = AppColors.successFor(context);
      icon = Icons.check_circle;
    } else {
      color = AppColors.dangerFor(context);
      icon = Icons.link_off;
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(_connectionChipRadius),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s3,
          vertical: AppDimens.s1,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(_connectionChipRadius),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 6),
            Text(
              status.statusLabelAr,
              style: AppTextStyles.bodySmallFor(context).copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textFor(context),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '· ${status.modeLabelAr}',
              style: AppTextStyles.bodySmallFor(context).copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textMutedFor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThinkingBubble extends StatelessWidget {
  const _ThinkingBubble();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        margin: const EdgeInsetsDirectional.only(bottom: AppDimens.s3),
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.s4,
          vertical: AppDimens.s3,
        ),
        decoration: BoxDecoration(
          color: AppColors.surfaceFor(context),
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          border: Border.all(color: AppColors.borderFor(context)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.primaryFor(context),
              ),
            ),
            const SizedBox(width: AppDimens.s3),
            Text(
              'يفكّر…',
              style: AppTextStyles.bodySmallFor(context).copyWith(
                color: AppColors.textMutedFor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// ترجمة رموز تحذيرات الخادم إلى عبارات عربية مفهومة.
///
/// القاعدة: لا يظهر رمز إنجليزي خام في الواجهة العربية أبداً. الرمز غير
/// المعروف إما أن يُسقط (لأن الرسالة العربية المصاحبة تقول المعنى بالفعل)
/// أو يُعرض كما هو إن كان عربية أصلاً.
const Map<String, String> _warningLabels = {
  'internal_error': 'خطأ داخلي في خدمة المساعد — لم يُحفظ أي شيء.',
  'not_found': 'لم يُعثر على المساعد المطلوب على هذا الجهاز.',
  'binary_failed': 'تعذّر تشغيل ملف المساعد الذكي.',
  'binary_timeout': 'استغرق تشغيل المساعد وقتاً أطول من المسموح.',
  'server_start_failed': 'تعذّر بدء خادم المساعد المحلي.',
  'server_unreachable': 'خادم المساعد المحلي لا يستجيب.',
  'unknown_provider': 'مزوّد النموذج غير معروف.',
  'unauthorized': 'انتهت صلاحية الجلسة — أعد تسجيل الدخول.',
  'network_error': 'تعذّر الوصول إلى خدمة المساعد الذكي.',
};

/// رموز لا تُعرض كتحذير:
/// • `disabled` — التفسير العربي يوضّح التعطيل.
/// • `stopped` — إيقاف متعمّد من المستخدم، يُعرض كحالة محايدة لا كخطأ.
const Set<String> _silentWarnings = {'disabled', 'stopped'};

/// عرض لوحة السجل الجانبية. لا يوجد رمز مكافئ في `AppDimens` لأنها
/// لوحة خاصة بهذه الشاشة، فهي ثابت مسمّى لا رقم سحري داخل الشجرة.
const double _historyPanelWidth = 300;

/// لون النص والأيقونة فوق **تعبئة دلالية صلبة** (خطر/تحذير).
///
/// في الوضع الليلي ألوان الدلالات فاتحة (`darkDanger` = Red 400)، فالنص
/// الأبيض فوقها يعطي تبايناً ≈2.8:1 وهو غير مقروء. الحبر الداكن يعطي
/// ≈6.5:1، وفي الوضع الفاتح يبقى الأبيض هو الصحيح.
Color _inkOnDangerFill(BuildContext context) =>
    AppColors.isDark(context) ? AppColors.darkBackground : Colors.white;
/// نصف قطر شريحة حالة الاتصال (كاملة الاستدارة: تتبع ارتفاعها).
const double _connectionChipRadius = 20;

final RegExp _arabicPattern = RegExp(r'[\u0600-\u06FF]');

/// عزل المقاطع اللاتينية والرقمية داخل نص عربي بمحارف العزل اليونيكودية
/// (LRI `U+2066` … PDI `U+2069`).
///
/// لماذا: خوارزمية الاتجاه الثنائي تُخطئ في ترتيب الرموز الملاصقة مثل
/// `INV-2024/001` أو `(v2.1)` وسط سطر عربي، فتُقرأ مقلوبة. العزل يجعل
/// كل مقطع يُرسم من اليسار لليمين كما كُتب.
///
/// زر «نسخ» يستخدم النص الأصلي من `message.content` بلا هذه المحارف،
/// أما التحديد اليدوي داخل الفقرة فقد يحملها — وهي محارف تنسيق غير مرئية
/// لا تُعطى شكلاً، فلا تظهر في اللصق.
String _isolateLatinRuns(String input) {
  if (input.isEmpty) return input;
  // الفاصلة العشرية/الألفية والرموز المحيطة تُضمّ إلى المقطع كي لا ينقسم
  // `1,250.00` أو `INV-2024/001` إلى شظايا تُعاد ترتيبها منفصلة.
  final run = RegExp(r'[A-Za-z0-9][A-Za-z0-9\-_/\.:,@#%]*');
  return input.replaceAllMapped(run, (m) {
    final value = m.group(0) ?? '';
    // مقطع قصير (حرف/رقم واحد) لا يُخطئ الخطاط ترتيبه، والعزل حوله يُثقل
    // القراءة البصرية بلا فائدة.
    if (value.length < 2) return value;
    return '\u2066$value\u2069';
  });
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.onCopy,
    required this.onOpenDraft,
    required this.onEditRequest,
  });

  final AiChatMessage message;
  final VoidCallback onCopy;
  final void Function(AiDraft draft) onOpenDraft;
  final void Function(AiDraft draft) onEditRequest;

  /// رد فاشل: تعذّر الوصول أو رفض الخادم — يُلوَّن بحدود الخطر.
  /// الإيقاف المتعمّد ليس فشلاً، والرد الذي وصل ولو بسطر واحد ليس فشلاً.
  bool get _isFailure {
    if (message.isUser || message.stopped) return false;
    if (message.failed) return true;
    return message.draft == null && message.content.trim().isEmpty;
  }

  /// التحذيرات بعد الترجمة والتنقية (بلا رموز إنجليزية خام).
  List<String> get _warnings {
    final out = <String>[];
    for (final raw in message.warnings) {
      final code = raw.trim();
      if (code.isEmpty || _silentWarnings.contains(code)) continue;
      final label = _warningLabels[code];
      if (label == null) {
        // نص عربي جاهز من الخادم يُعرض كما هو؛ الرمز المجهول يُسقط.
        if (_arabicPattern.hasMatch(code)) out.add(code);
        continue;
      }
      if (!out.contains(label)) out.add(label);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    final failed = _isFailure;
    final borderColor = isUser
        ? AppColors.primaryFor(context).withValues(alpha: 0.35)
        : failed
            ? AppColors.dangerFor(context).withValues(alpha: 0.45)
            : AppColors.borderFor(context);
    final fillColor = isUser
        ? AppColors.primaryFor(context).withValues(alpha: 0.08)
        : failed
            ? AppColors.dangerContainerFor(context).withValues(alpha: 0.55)
            : AppColors.surfaceFor(context);

    return Align(
      alignment: isUser
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 760),
        margin: const EdgeInsetsDirectional.only(bottom: AppDimens.s4),
        child: Column(
          crossAxisAlignment:
              isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(AppDimens.s4),
              decoration: BoxDecoration(
                color: fillColor,
                borderRadius: BorderRadius.circular(AppDimens.radiusCard),
                border: Border.all(color: borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!isUser && (message.intent.isDraft || failed))
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        bottom: AppDimens.s2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (failed)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.dangerFor(context),
                                borderRadius: BorderRadius.circular(
                                  AppDimens.radiusChip,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.error_outline,
                                    size: 12,
                                    color: _inkOnDangerFill(context),
                                  ),
                                  const SizedBox(width: AppDimens.s1),
                                  Text(
                                    'لم يكتمل الرد',
                                    style: AppTextStyles.bodySmallFor(context)
                                        .copyWith(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: _inkOnDangerFill(context),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.totalAccentFor(context)
                                    .withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(
                                  AppDimens.radiusChip,
                                ),
                              ),
                              child: Text(
                                message.intent.labelAr,
                                style: AppTextStyles.bodySmallFor(context)
                                    .copyWith(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.totalAccentFor(context),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  SelectableText(
                    message.content.trim().isEmpty
                        ? 'لم يصل رد من المساعد الذكي. حاول مرة أخرى.'
                        : _isolateLatinRuns(message.content),
                    style: AppTextStyles.bodyMediumFor(context).copyWith(
                      color: AppColors.textFor(context),
                      height: 1.75,
                    ),
                  ),
                  if (message.stopped)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        top: AppDimens.s2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.stop_circle_outlined,
                            size: 14,
                            color: AppColors.textMutedFor(context),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'أوقفت هذا الطلب',
                            style: AppTextStyles.bodySmallFor(context).copyWith(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textMutedFor(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (!isUser) ...[
                    const SizedBox(height: AppDimens.s2),
                    Row(
                      children: [
                        IconButton(
                          tooltip: 'نسخ',
                          onPressed: onCopy,
                          icon: const Icon(Icons.copy_all_outlined, size: 16),
                          visualDensity: VisualDensity.compact,
                          color: AppColors.textMutedFor(context),
                        ),
                        if (message.hasSourceInfo)
                          Flexible(child: _SourceLine(message: message)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (_warnings.isNotEmpty)
              Padding(
                padding: const EdgeInsetsDirectional.only(top: AppDimens.s2),
                child: _WarningsBlock(
                  warnings: _warnings,
                  danger: failed,
                ),
              ),
            if (message.draft != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(top: AppDimens.s3),
                child: _DraftCard(
                  draft: message.draft!,
                  onOpenAsReview: () => onOpenDraft(message.draft!),
                  onEditRequest: () => onEditRequest(message.draft!),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// سطر مصدر الرد: النموذج و/أو المزوّد وزمن الاستجابة وسياق المنشأة.
/// يظهر فقط عندما يعيد الخادم شيئاً فعلياً، فلا يتضخّم الرد بلا فائدة.
class _SourceLine extends StatelessWidget {
  const _SourceLine({required this.message});

  final AiChatMessage message;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[];
    if (message.modelId.isNotEmpty) parts.add(message.modelId);
    if (message.providerId.isNotEmpty) parts.add(message.providerId);
    if (message.latencyMs > 0) parts.add(_formatLatency(message.latencyMs));
    if (message.contextNoteAr.isNotEmpty) parts.add(message.contextNoteAr);

    final style = AppTextStyles.bodySmallFor(context).copyWith(
      fontSize: 10.5,
      color: AppColors.textMutedFor(context),
    );

    return Wrap(
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0) Text('·', style: style),
          // معرّفات النماذج لاتينية: تُعزل LTR كي لا يتشوّه ترتيبها
          // والرموز الملاصقة داخل السطر العربي.
          Text(
            parts[i],
            style: style,
            textDirection:
                _isLatinHeavy(parts[i]) ? TextDirection.ltr : null,
          ),
        ],
      ],
    );
  }

  static bool _isLatinHeavy(String value) {
    if (value.isEmpty) return false;
    if (_arabicPattern.hasMatch(value)) return false;
    return RegExp(r'[A-Za-z]').hasMatch(value);
  }

  static String _formatLatency(int ms) {
    if (ms < 1000) return '$ms م.ث';
    final seconds = ms / 1000;
    return '${seconds.toStringAsFixed(seconds < 10 ? 1 : 0)} ث';
  }
}

class _WarningsBlock extends StatelessWidget {
  const _WarningsBlock({required this.warnings, this.danger = false});

  final List<String> warnings;

  /// التحذير المصاحب لرد فاشل يُلوَّن بلون الخطر لا بلون التحذير.
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final tone =
        danger ? AppColors.dangerFor(context) : AppColors.warningFor(context);
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppDimens.radiusInput),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: warnings
            .map(
              (w) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      danger ? Icons.error_outline : Icons.info_outline,
                      size: 14,
                      color: tone,
                    ),
                    const SizedBox(width: AppDimens.s2),
                    Expanded(
                      child: Text(
                        w,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 12,
                          color: AppColors.textFor(context),
                          height: 1.6,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
  }
}

/// بطاقة معاينة المسودة — الإجماليات بلون أزرق داكن عالي التباين.
class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.draft,
    required this.onOpenAsReview,
    required this.onEditRequest,
  });

  final AiDraft draft;
  final VoidCallback onOpenAsReview;
  final VoidCallback onEditRequest;

  @override
  Widget build(BuildContext context) {
    final surface = AppColors.surfaceFor(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 760),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.totalAccentFor(context).withValues(alpha: 0.35)),
        boxShadow: [
          BoxShadow(
            color: AppColors.totalAccentFor(context).withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // رأس البطاقة
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.s4,
              vertical: AppDimens.s3,
            ),
            decoration: BoxDecoration(
              color: AppColors.totalAccentFor(context).withValues(alpha: 0.07),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppDimens.radiusCard),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.receipt_long_outlined,
                  size: 18,
                  color: AppColors.totalAccentFor(context),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    draft.titleAr,
                    style: AppTextStyles.titleSmallFor(context).copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppColors.totalAccentFor(context),
                    ),
                  ),
                ),
                Text(
                  'الثقة ${(draft.confidence * 100).round()}%',
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppDimens.s4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // بيانات الطرف والتاريخ
                Wrap(
                  spacing: AppDimens.s5,
                  runSpacing: AppDimens.s2,
                  children: [
                    if (draft.partyName.isNotEmpty)
                      _MetaItem(
                        label: draft.isSales ? 'العميل' : 'المورد',
                        value: draft.partyName,
                      ),
                    if (draft.date.isNotEmpty)
                      _MetaItem(label: 'التاريخ', value: draft.date),
                    _MetaItem(label: 'العملة', value: draft.currency),
                  ],
                ),
                const SizedBox(height: AppDimens.s4),

                // بنود الفاتورة
                if (draft.lines.isNotEmpty) ...[
                  _DraftLinesTable(lines: draft.lines, draft: draft),
                  const SizedBox(height: AppDimens.s3),
                ],

                // أطراف القيد
                if (draft.sides.isNotEmpty) ...[
                  _DraftSidesTable(draft: draft),
                  const SizedBox(height: AppDimens.s3),
                ],

                // الإجمالي
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.s4,
                    vertical: AppDimens.s3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.totalAccentFor(context).withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(AppDimens.radiusInput),
                  ),
                  child: Row(
                    children: [
                      Text(
                        draft.isJournal ? 'متوازن' : 'الإجمالي',
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textFor(context),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        draft.isJournal
                            ? (draft.isBalanced ? 'نعم' : 'لا')
                            : formatMoney(draft.amountTotal),
                        style: AppTextStyles.titleSmallFor(context).copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: AppColors.totalAccentFor(context),
                        ),
                      ),
                      if (!draft.isJournal) ...[
                        const SizedBox(width: 6),
                        Text(
                          draft.currency,
                          style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.totalAccentFor(context),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                if (draft.notes.isNotEmpty) ...[
                  const SizedBox(height: AppDimens.s3),
                  Text(
                    draft.notes,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12,
                      color: AppColors.textMutedFor(context),
                      height: 1.6,
                    ),
                  ),
                ],

                const SizedBox(height: AppDimens.s4),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: onOpenAsReview,
                      icon: const Icon(Icons.edit_note, size: 18),
                      label: const Text('فتح كمسودة ومراجعتها'),
                      style: ElevatedButton.styleFrom(
                        // في الوضع الليلي يصبح `totalAccentFor` أزرق فاتحاً
                        // (‎#93C5FD)، فلا يصلح عليه نص أبيض. الحاوية مع لون
                        // الإجمالي تحقّق تبايناً واضحاً في الوضعين.
                        backgroundColor:
                            AppColors.totalContainerFor(context),
                        foregroundColor: AppColors.totalAccentFor(context),
                        side: BorderSide(
                          color: AppColors.totalAccentFor(context)
                              .withValues(alpha: 0.45),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusInput),
                        ),
                        elevation: 0,
                      ),
                    ),
                    const SizedBox(width: AppDimens.s3),
                    OutlinedButton.icon(
                      onPressed: onEditRequest,
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('تعديل الطلب'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textFor(context),
                        side: BorderSide(color: AppColors.borderFor(context)),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimens.radiusInput),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppDimens.s2),
                Text(
                  'لن يُحفظ شيء تلقائياً — ستُراجع البيانات وتؤكّد الحفظ بنفسك.',
                  style: AppTextStyles.bodySmallFor(context).copyWith(
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                    color: AppColors.textMutedFor(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DraftLinesTable extends StatelessWidget {
  const _DraftLinesTable({required this.lines, required this.draft});

  final List<AiDraftLine> lines;
  final AiDraft draft;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.s3,
            vertical: AppDimens.s2,
          ),
          decoration: BoxDecoration(
            color: AppColors.scaffoldFor(context),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
          ),
          child: Row(
            children: [
              Expanded(
                flex: 4,
                child: Text('الصنف', style: _headStyle(context)),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'الكمية',
                  textAlign: TextAlign.center,
                  style: _headStyle(context),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'السعر',
                  textAlign: TextAlign.center,
                  style: _headStyle(context),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'الإجمالي',
                  textAlign: TextAlign.end,
                  style: _headStyle(context),
                ),
              ),
            ],
          ),
        ),
        ...lines.map(
          (line) => Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.s3,
              vertical: AppDimens.s3,
            ),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: AppColors.borderFor(context)),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 4,
                  child: Text(
                    line.productName.isEmpty
                        ? (line.productCode.isEmpty ? '—' : line.productCode)
                        : line.productName,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    formatMoney(line.quantity),
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    formatMoney(line.unitPrice),
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    formatMoney(line.total),
                    textAlign: TextAlign.end,
                    textDirection: TextDirection.ltr,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.totalAccentFor(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  TextStyle _headStyle(BuildContext context) =>
      AppTextStyles.bodySmallFor(context).copyWith(
        fontSize: 11.5,
        fontWeight: FontWeight.w800,
        color: AppColors.textMutedFor(context),
      );
}

class _DraftSidesTable extends StatelessWidget {
  const _DraftSidesTable({required this.draft});

  final AiDraft draft;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.s3,
            vertical: AppDimens.s2,
          ),
          decoration: BoxDecoration(
            color: AppColors.scaffoldFor(context),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
          ),
          child: Row(
            children: [
              Expanded(flex: 5, child: Text('الحساب', style: _headStyle(context))),
              Expanded(
                flex: 2,
                child: Text(
                  'مدين',
                  textAlign: TextAlign.center,
                  style: _headStyle(context),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'دائن',
                  textAlign: TextAlign.center,
                  style: _headStyle(context),
                ),
              ),
            ],
          ),
        ),
        ...draft.sides.map(
          (side) => Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.s3,
              vertical: AppDimens.s3,
            ),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: AppColors.borderFor(context)),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Text(
                    side.accountName.isEmpty
                        ? (side.accountCode.isEmpty ? '—' : side.accountCode)
                        : '${side.accountName}${side.accountCode.isEmpty ? '' : ' (${side.accountCode})'}',
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    side.debit > 0 ? formatMoney(side.debit) : '—',
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    side.credit > 0 ? formatMoney(side.credit) : '—',
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    style: AppTextStyles.bodySmallFor(context).copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.s3,
            vertical: AppDimens.s3,
          ),
          child: Row(
            children: [
              Text(
                'المجموع',
                style: AppTextStyles.bodySmallFor(context).copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textFor(context),
                ),
              ),
              const Spacer(),
              // المبالغ تُعزل LTR داخل سطر عربي: لولا العزل لقفز الفاصل
              // «·» بين الرقمين وتشوّه ترتيب «مدين / دائن».
              _AmountChip(
                label: 'مدين',
                value: formatMoney(draft.totalDebit),
                color: AppColors.totalAccentFor(context),
              ),
              const SizedBox(width: AppDimens.s3),
              _AmountChip(
                label: 'دائن',
                value: formatMoney(draft.totalCredit),
                color: AppColors.totalAccentFor(context),
              ),
            ],
          ),
        ),
      ],
    );
  }

  TextStyle _headStyle(BuildContext context) =>
      AppTextStyles.bodySmallFor(context).copyWith(
        fontSize: 11.5,
        fontWeight: FontWeight.w800,
        color: AppColors.textMutedFor(context),
      );
}

class _MetaItem extends StatelessWidget {
  const _MetaItem({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label: ',
          style: AppTextStyles.bodySmallFor(context).copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.textMutedFor(context),
          ),
        ),
        Text(
          value,
          style: AppTextStyles.bodySmallFor(context).copyWith(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: AppColors.textFor(context),
          ),
        ),
      ],
    );
  }
}

class _HistoryPanel extends StatelessWidget {
  const _HistoryPanel({
    required this.conversations,
    required this.activeId,
    required this.onOpen,
    required this.onDelete,
    required this.onClearAll,
    required this.onClose,
  });

  final List<AiConversation> conversations;
  final String? activeId;
  final void Function(AiConversation) onOpen;
  final void Function(AiConversation) onDelete;
  final VoidCallback onClearAll;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.surfaceFor(context),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(AppDimens.s3),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'المحادثات المحفوظة',
                    style: AppTextStyles.titleSmallFor(context).copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                if (conversations.isNotEmpty)
                  IconButton(
                    tooltip: 'مسح كل المحادثات',
                    onPressed: onClearAll,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    visualDensity: VisualDensity.compact,
                    color: AppColors.dangerFor(context),
                  ),
                IconButton(
                  onPressed: onClose,
                  icon: const Icon(Icons.close, size: 18),
                  visualDensity: VisualDensity.compact,
                  color: AppColors.textMutedFor(context),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: conversations.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(AppDimens.s4),
                      child: Text(
                        'لا توجد محادثات محفوظة بعد.',
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodySmallFor(context).copyWith(
                          fontSize: 12,
                          color: AppColors.textMutedFor(context),
                        ),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: AppDimens.s2),
                    itemCount: conversations.length,
                    itemBuilder: (context, index) {
                      final c = conversations[index];
                      final selected = c.id == activeId;
                      return ListTile(
                        dense: true,
                        selected: selected,
                        selectedTileColor:
                            AppColors.primaryFor(context).withValues(alpha: 0.08),
                        leading: Icon(
                          Icons.chat_bubble_outline,
                          size: 16,
                          color: selected
                              ? AppColors.primaryTextFor(context)
                              : AppColors.textMutedFor(context),
                        ),
                        title: Text(
                          c.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySmallFor(context).copyWith(
                            fontSize: 12.5,
                            fontWeight:
                                selected ? FontWeight.w800 : FontWeight.w600,
                            color: AppColors.textFor(context),
                          ),
                        ),
                        trailing: IconButton(
                          onPressed: () => onDelete(c),
                          icon: const Icon(Icons.delete_outline, size: 16),
                          visualDensity: VisualDensity.compact,
                          color: AppColors.dangerFor(context),
                        ),
                        onTap: () => onOpen(c),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// شريحة مبلغ/تصنيف صغيرة: تسمية عربية + قيمة لاتينية معزولة LTR.
class _AmountChip extends StatelessWidget {
  const _AmountChip({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          style: AppTextStyles.bodySmallFor(context).copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.textMutedFor(context),
          ),
        ),
        Text(
          value,
          textDirection: TextDirection.ltr,
          style: AppTextStyles.bodySmallFor(context).copyWith(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }
}

/// زر «العودة إلى الأسفل» — يظهر فقط حين يصعد المستخدم لقراءة ردود سابقة،
/// كي لا يُسحب قسراً إلى الذيل عند وصول رد جديد.
class _ScrollToBottomButton extends StatelessWidget {
  const _ScrollToBottomButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.primaryFor(context),
      shape: const CircleBorder(),
      elevation: 3,
      shadowColor: Colors.black26,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.all(AppDimens.s2),
          child: Icon(
            Icons.keyboard_arrow_down,
            size: 20,
            color: AppColors.textOnPrimary,
          ),
        ),
      ),
    );
  }
}
