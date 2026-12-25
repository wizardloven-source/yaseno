// lib/presentation/screens/setup/setup_tour_screen.dart
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:ya_seen_erp_flutter/services/onboarding_service.dart';
import 'package:ya_seen_erp_flutter/services/setup_strings.dart';
import 'package:ya_seen_erp_flutter/theme/app_colors.dart';
import 'package:ya_seen_erp_flutter/theme/app_text_styles.dart';

class SetupTourScreen extends StatefulWidget {
  const SetupTourScreen({super.key});

  @override
  State<SetupTourScreen> createState() => _SetupTourScreenState();
}

class _SetupTourScreenState extends State<SetupTourScreen> {
  final PageController _controller = PageController();
  late SetupL10n _l10n;
  bool _loading = true;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _l10n = const SetupL10n(true);
    _init();
  }

  Future<void> _init() async {
    final lang = await OnboardingService.instance.fetchLanguage();
    if (!mounted) return;
    setState(() {
      _l10n = SetupL10n(lang.toLowerCase().startsWith('en') || lang == 'fr' ? false : true);
      _loading = false;
    });
  }

  List<({IconData icon, String title, String desc, Color color})> get _slides {
    final l = _l10n;
    return [
      (icon: Icons.dashboard, title: l.t('tourDashboard'), desc: l.t('tourDashboardDesc'), color: AppColors.dashboardBlue),
      (icon: Icons.storage_outlined, title: l.t('tourData'), desc: l.t('tourDataDesc'), color: AppColors.dashboardGreen),
      (icon: Icons.upload_file, title: l.t('tourImport'), desc: l.t('tourImportDesc'), color: AppColors.dashboardOrange),
      (icon: Icons.settings_outlined, title: l.t('tourSettings'), desc: l.t('tourSettingsDesc'), color: AppColors.dashboardPurple),
    ];
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _finish() {
    OnboardingService.instance.markDone();
    context.go('/');
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final slides = _slides;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 12),
            Text(_l10n.t('tourTitle'), style: AppTextStyles.headlineSmall),
            const SizedBox(height: 8),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: slides.length + 1,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, index) {
                  if (index == slides.length) return _finalSlide();
                  return _slide(slides[index]);
                },
              ),
            ),
            _indicator(slides.length + 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Row(
                children: [
                  if (_page > 0)
                    OutlinedButton.icon(
                      onPressed: () => _controller.previousPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOut,
                      ),
                      icon: const Icon(Icons.arrow_back),
                      label: Text(_l10n.t('back')),
                    ),
                  const Spacer(),
                  if (_page < slides.length)
                    FilledButton.icon(
                      onPressed: () => _controller.nextPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOut,
                      ),
                      icon: const Icon(Icons.arrow_forward),
                      label: Text(_l10n.t('next')),
                    )
                  else
                    FilledButton.icon(
                      onPressed: _finish,
                      icon: const Icon(Icons.check),
                      label: Text(_l10n.t('finishNow')),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _slide(({IconData icon, String title, String desc, Color color}) s) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 132,
            height: 132,
            decoration: BoxDecoration(
              color: s.color,
              borderRadius: BorderRadius.circular(32),
              boxShadow: [
                BoxShadow(
                  color: s.color.withValues(alpha: 0.3),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Icon(s.icon, size: 60, color: Colors.white),
          ),
          const SizedBox(height: 32),
          Text(s.title, style: AppTextStyles.headlineMedium, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Text(
            s.desc,
            style: AppTextStyles.bodyLarge,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _finalSlide() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 132,
            height: 132,
            decoration: BoxDecoration(
              color: AppColors.success,
              borderRadius: BorderRadius.circular(32),
              boxShadow: [
                BoxShadow(
                  color: AppColors.success.withValues(alpha: 0.3),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: const Icon(Icons.rocket_launch, size: 60, color: Colors.white),
          ),
          const SizedBox(height: 32),
          Text(_l10n.t('tourFinalTitle'), style: AppTextStyles.headlineMedium, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Text(
            _l10n.t('tourFinalSub'),
            style: AppTextStyles.bodyLarge,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _indicator(int count) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: i == _page ? 22 : 8,
            height: 8,
            decoration: BoxDecoration(
              color: i == _page ? AppColors.primary : AppColors.outlineVariant,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    );
  }
}