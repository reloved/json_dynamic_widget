import 'package:flutter_test/flutter_test.dart';
import 'package:json_dynamic_widget/json_dynamic_widget.dart';

Map<String, dynamic> _text(String text) => {
  'type': 'text',
  'args': {'text': text},
};

void main() {
  group('generated ids', () {
    test('are stable for the same JSON', () {
      final json = _text('hello');

      final a = JsonWidgetData.fromDynamic(json);
      final b = JsonWidgetData.fromDynamic(json);

      expect(a.jsonWidgetId, b.jsonWidgetId);
      expect(a.hasProvidedId, isFalse);
      expect(a.toJson().containsKey('id'), isFalse);
    });

    test('are unique for equal JSON', () {
      final a = JsonWidgetData.fromDynamic(_text('hello'));
      final b = JsonWidgetData.fromDynamic(_text('hello'));

      expect(a.jsonWidgetId, isNot(b.jsonWidgetId));
    });

    test('are unique per registry', () {
      final json = _text('hello');

      final a = JsonWidgetData.fromDynamic(json);
      final b = JsonWidgetData.fromDynamic(
        json,
        registry: JsonWidgetRegistry(parent: JsonWidgetRegistry.instance),
      );

      expect(a.jsonWidgetId, isNot(b.jsonWidgetId));
    });

    test('keep provided ids', () {
      final data = JsonWidgetData.fromDynamic({..._text('x'), 'id': 'mine'});

      expect(data.jsonWidgetId, 'mine');
      expect(data.hasProvidedId, isTrue);
      expect(data.toJson()['id'], 'mine');
    });
  });

  group('model memoization', () {
    test('reuses the model for static args', () {
      final data = JsonWidgetData.fromDynamic({
        'type': 'padding',
        'args': {'padding': 8, 'child': _text('a')},
      });

      final first = data.jsonWidgetBuilder().createModel(data: data);
      final second = data.jsonWidgetBuilder().createModel(data: data);

      expect(identical(first, second), isTrue);
    });

    test('decodes again when args contain expressions', () {
      final registry = JsonWidgetRegistry(values: {'pad': 8});
      final data = JsonWidgetData.fromDynamic({
        'type': 'padding',
        'args': {'padding': r'${pad}', 'child': _text('a')},
      }, registry: registry);

      final first =
          data.jsonWidgetBuilder().createModel(data: data)
              as JsonPaddingBuilderModel;
      registry.setValue('pad', 16);
      final second =
          data.jsonWidgetBuilder().createModel(data: data)
              as JsonPaddingBuilderModel;

      expect(first.padding, const EdgeInsets.all(8));
      expect(second.padding, const EdgeInsets.all(16));
    });
  });

  group('expressions', () {
    test('read values changed earlier in the same expression', () {
      final registry = JsonWidgetRegistry(values: {'count': 1});
      registry.registerFunction('bump', ({args, required registry}) {
        registry.setValue('count', 2);
        return 0;
      });

      final result = ExpressionArgProcessor()
          .process(registry, r'${count + bump() + count}', <String>{})
          .value;

      expect(result, 3);
    });

    test('collect listen variables', () {
      final registry = JsonWidgetRegistry(values: {'a': 1, 'b': 2});

      final processed = ExpressionArgProcessor().process(
        registry,
        r'${a + b + a}',
        null,
      );

      expect(processed.value, 4);
      expect(processed.jsonWidgetListenVariables, {'a', 'b'});
    });
  });

  group('value listeners', () {
    test('only notify listeners of the changed key', () async {
      final registry = JsonWidgetRegistry();
      var a = 0;
      var b = 0;
      final removeA = registry.addValueListener(['a'], () => a++);
      registry.addValueListener(['b'], () => b++);

      registry.setValue('a', 1);
      await Future<void>.delayed(Duration.zero);
      expect((a, b), (1, 0));

      removeA();
      registry.setValue('a', 2);
      await Future<void>.delayed(Duration.zero);
      expect(a, 1);
    });

    test('are notified of parent changes', () async {
      final parent = JsonWidgetRegistry();
      final child = JsonWidgetRegistry(parent: parent);
      var calls = 0;
      child.addValueListener(['a'], () => calls++);

      parent.setValue('a', 1);
      await Future<void>.delayed(Duration.zero);

      expect(calls, 1);
    });
  });

  testWidgets('listening widgets rebuild with new args', (tester) async {
    final registry = JsonWidgetRegistry(values: {'label': 'one'});
    Widget build(String suffix) {
      final data = JsonWidgetData.fromDynamic({
        'type': 'text',
        'id': 'label',
        'listen': ['label'],
        'args': {'text': r'${label + "' + suffix + r'"}'},
      }, registry: registry);

      return MaterialApp(
        home: Builder(builder: (context) => data.build(context: context)),
      );
    }

    await tester.pumpWidget(build('!'));
    expect(find.text('one!'), findsOneWidget);

    await tester.pumpWidget(build('?'));
    expect(find.text('one?'), findsOneWidget);

    registry.setValue('label', 'two');
    await tester.pump();
    await tester.pump();
    expect(find.text('two?'), findsOneWidget);
  });
}
