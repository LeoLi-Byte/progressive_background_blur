import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:progressive_background_blur/progressive_background_blur.dart';

void main() {
  test('public constants match the shader contract', () {
    expect(ProgressiveBlur.maxSigma, 100);
    expect(ProgressiveBlur.shaderAssetKey, 'packages/progressive_background_blur/lib/shaders/progressive_blur.frag');
  });

  testWidgets('zero sigma renders child directly', (WidgetTester tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: ProgressiveBlur(sigmaStart: -10, sigmaEnd: -20, child: Text('content')),
      ),
    );

    expect(find.text('content'), findsOneWidget);
  });

  testWidgets('null child follows RenderProxyBox sizing rules', (WidgetTester tester) async {
    Widget buildApp({required bool tight}) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: tight
              ? const SizedBox(width: 120, height: 80, child: ProgressiveBlur(sigmaEnd: 0))
              : const ProgressiveBlur(sigmaEnd: 0),
        ),
      );
    }

    await tester.pumpWidget(buildApp(tight: false));
    expect(tester.getSize(find.byType(ProgressiveBlur)), Size.zero);

    await tester.pumpWidget(buildApp(tight: true));
    expect(tester.getSize(find.byType(ProgressiveBlur)), const Size(120, 80));
  });
}
