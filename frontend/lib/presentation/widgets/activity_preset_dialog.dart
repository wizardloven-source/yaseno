/// YAseen ERP — معاينة «قالب النشاط الجاهز» (حوار مستقلّ عن المساعد الذكي)
/// ======================================================================
///
/// القاعدة الذهبية: **لا حفظ من هنا إطلاقاً**.
/// هذا الحوار يعرض القوالب الأربعة وملخّصها وما ستغيّره فقط، ثم يفتح
/// شاشة الإعدادات على تبويب «قالب النشاط» لمراجعة الفروق وتطبيقها على
/// المسودة — والحفظ يتم من الزرّ الواحد أسفل الإعدادات «حفظ كافة الإعدادات».
///
/// الموضع الرسمي للقالب: **الإعدادات ← قالب النشاط**. أُخرج الحوار من نافذة
/// المساعد الذكي (المحادثة والتحليل فقط)، وبقي الحوار مستدعىً برمجياً
/// (دالة `showActivityPresetDialog`) للتوافق الخلفي.
///
/// يعمل بلا إنترنت: القوالب الأربعة مُضمّنة محلياً في `PresetService`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../services/module_visibility.dart';
import '../../services/preset_service.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import 'app_toast.dart';
import 'app_widgets.dart';

/// يفتح حوار معاينة القوالب. لا يكتب شيئاً في قاعدة البيانات.
Future<void> showActivityPresetDialog(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (_) => const ActivityPresetDialog(),
  );
}

class ActivityPresetDialog extends StatefulWidget {
  const ActivityPresetDialog({super.key});

  @override
  State<ActivityPresetDialog> createState() => _ActivityPresetDialogState();
}

class _ActivityPresetDialogState extends State<ActivityPresetDialog> {
  List<ActivityPreset> _presets = const <ActivityPreset>[];
  String _selected = '';
  PresetDraft? _draft;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await PresetService.instance.presets();
    if (!mounted) return;
    final current = ModuleVisibility.instance.activePreset;
    setState(() {
      _presets = list;
      _loading = false;
      _selected = list.any((p) => p.key == current)
          ? current
          : (list.isNotEmpty ? list.first.key : '');
    });
    if (_selected.isNotEmpty) unawaited(_preview(_selected));
  }

  Future<void> _preview(String key) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _selected = key;
      _draft = null;
    });
    // لقطة الإعدادات الحالية تُقرأ من الخادم؛ عند الفشل تُعاد لقطة فارغة
    // ويبقى العرض صالحاً لأن الفروق تُحسب على أساس الافتراضيات.
    final draft = await PresetService.instance.draft(
      presetKey: key,
      current: const <String, dynamic>{},
    );
    if (!mounted) return;
    setState(() {
      _draft = draft;
      _busy = false;
    });
  }

  /// يفتح الإعدادات على تبويب القالب مع اختيار القالب مسبقاً.
  void _openInSettings() {
    if (_selected.isEmpty) {
      AppToast.info(context, 'اختر قالب نشاط أولاً.');
      return;
    }
    PresetService.instance.pendingPresetKey = _selected;
    Navigator.of(context).maybePop();
    context.go('/settings');
  }

  static IconData _iconFor(String name) {
    switch (name) {
      case 'storefront':
        return Icons.storefront_outlined;
      case 'business_center':
        return Icons.business_center_outlined;
      case 'medical_services':
      case 'health_and_safety':
        return Icons.medical_services_outlined;
      case 'agriculture':
        return Icons.agriculture_outlined;
      default:
        return Icons.tune;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.all(AppDimens.s4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _header(context),
              const SizedBox(height: AppDimens.s3),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : SingleChildScrollView(child: _body(context)),
              ),
              const SizedBox(height: AppDimens.s3),
              _footer(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(Icons.tune, size: 22, color: AppColors.primaryTextFor(context)),
        const SizedBox(width: AppDimens.s2),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'قالب النشاط الجاهز',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textFor(context),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'اختر نشاطك لترى ما سيتغيّر — المعاينة فقط، ولا يُحفظ شيء هنا.',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: AppColors.textMutedFor(context),
                ),
              ),
            ],
          ),
        ),
        IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          tooltip: 'إغلاق',
          icon: const Icon(Icons.close, size: 20),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    if (_presets.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppDimens.s5),
        child: Text(
          'تعذّر تحميل قوالب النشاط الآن. يمكنك اختيارها لاحقاً من '
          'الإعدادات ← قالب النشاط.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.7,
            color: AppColors.textMutedFor(context),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LayoutBuilder(
          builder: (context, constraints) {
            final twoCols = constraints.maxWidth >= 560;
            final cards = _presets.map((p) => _presetCard(context, p)).toList();
            if (!twoCols) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final c in cards) ...<Widget>[
                    c,
                    const SizedBox(height: AppDimens.s2),
                  ],
                ],
              );
            }
            return Wrap(
              spacing: AppDimens.s2,
              runSpacing: AppDimens.s2,
              children: cards
                  .map((c) => SizedBox(
                        width: (constraints.maxWidth - AppDimens.s2) / 2,
                        child: c,
                      ))
                  .toList(),
            );
          },
        ),
        const SizedBox(height: AppDimens.s3),
        _draftPreview(context),
      ],
    );
  }

  Widget _presetCard(BuildContext context, ActivityPreset preset) {
    final selected = preset.key == _selected;
    return InkWell(
      onTap: _busy ? null : () => _preview(preset.key),
      borderRadius: BorderRadius.circular(AppDimens.radiusCard),
      child: Container(
        padding: const EdgeInsets.all(AppDimens.s3),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.totalContainerFor(context)
              : AppColors.surfaceFor(context),
          borderRadius: BorderRadius.circular(AppDimens.radiusCard),
          border: Border.all(
            color: selected
                ? AppColors.totalAccentFor(context)
                : AppColors.borderFor(context),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  _iconFor(presetIconName(preset.key)),
                  size: 20,
                  color: selected
                      ? AppColors.totalAccentFor(context)
                      : AppColors.primaryTextFor(context),
                ),
                const SizedBox(width: AppDimens.s2),
                Expanded(
                  child: Text(
                    preset.nameAr,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textFor(context),
                    ),
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_circle,
                    size: 17,
                    color: AppColors.totalAccentFor(context),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              preset.summaryAr,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: AppColors.textMutedFor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _draftPreview(BuildContext context) {
    final draft = _draft;
    if (draft == null) {
      return const SizedBox.shrink();
    }
    if (!draft.ok) {
      return Text(
        draft.messageAr.isEmpty ? 'تعذّر تجهيز المعاينة.' : draft.messageAr,
        style: TextStyle(
          fontSize: 12,
          color: AppColors.textMutedFor(context),
        ),
      );
    }
    final changes = draft.changes.take(6).toList();
    return Container(
      padding: const EdgeInsets.all(AppDimens.s3),
      decoration: BoxDecoration(
        color: AppColors.scaffoldFor(context),
        borderRadius: BorderRadius.circular(AppDimens.radiusCard),
        border: Border.all(color: AppColors.borderFor(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'ما سيتغيّر مع «${draft.nameAr}»',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textFor(context),
                  ),
                ),
              ),
              const SizedBox(width: AppDimens.s2),
              Text(
                '${draft.changedCount} تغيير',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.totalAccentFor(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.s2),
          if (changes.isEmpty)
            Text(
              'الإعدادات الحالية مطابقة لهذا القالب.',
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.textMutedFor(context),
              ),
            )
          else
            for (final change in changes)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        change.labelAr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMutedFor(context),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppDimens.s2),
                    Text(
                      '← ${change.after}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textFor(context),
                      ),
                    ),
                  ],
                ),
              ),
          if (draft.changedCount > changes.length)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'و${draft.changedCount - changes.length} تغييراً آخر…',
                style: TextStyle(
                  fontSize: 11,
                  color: AppColors.textMutedFor(context),
                ),
              ),
            ),
          if (draft.disabledModules.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              'وحدات ستُخفى من القائمة: ${draft.disabledModules.length}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: AppColors.textMutedFor(context),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _footer(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            'لن تُطبَّق التغييرات إلا بعد مراجعتها في الإعدادات ثم «حفظ كافة الإعدادات».',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              height: 1.5,
              color: AppColors.textMutedFor(context),
            ),
          ),
        ),
        const SizedBox(width: AppDimens.s3),
        AppButton(
          label: 'إغلاق',
          variant: AppButtonVariant.cancel,
          onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: AppDimens.s2),
        AppButton(
          label: 'مراجعة في الإعدادات',
          icon: Icons.tune,
          loading: _busy,
          onPressed: _selected.isEmpty ? null : _openInSettings,
        ),
      ],
    );
  }
}
