import 'package:flutter/foundation.dart';
import 'package:json_dynamic_widget/json_dynamic_widget.dart';
import 'package:logging/logging.dart';

/// Builder that builds dynamic widgets from JSON or other Map-like structures.
/// Applications can register their own types and builders through the
/// [JsonWidgetRegistry].
@immutable
abstract class JsonWidgetBuilder {
  /// Constructs the builder by stating whether the widget being built is a
  /// [PreferredSizeWidget] or not.
  const JsonWidgetBuilder({
    required this.args,
    this.preferredSizeWidget = false,
  });

  static final JsonWidgetData kDefaultChild = JsonWidgetData(
    jsonWidgetArgs: const {},
    jsonWidgetBuilder: () => const JsonNoOpBuilder(args: <String, dynamic>{}),
    // child: null,
    jsonWidgetListenVariables: const {},
    jsonWidgetRegistry: JsonWidgetRegistry.instance,
    jsonWidgetType: JsonSizedBoxBuilder.kType,
  );

  final dynamic args;
  final bool preferredSizeWidget;

  /// Returns the type of widget this widget contains.
  String get type;

  JsonWidgetBuilderModel createModel({
    ChildWidgetBuilder? childBuilder,
    required JsonWidgetData data,
  });

  static final _models = Expando<_MemoizedModel>('JsonWidgetBuilder.model');
  static final _staticArgs = Expando<bool>('JsonWidgetBuilder.staticArgs');
  static final _expression = RegExp(r'^\${\s*(.*?)\s*}$');

  /// Returns the model for [args], creating it with [create] at most once per
  /// args map, builder [type] and [registry] when the args contain no `${...}`
  /// expressions. Such models only depend on the raw args, so decoding them
  /// again on every build is wasted work. Callers must not mutate args maps in
  /// place after building them; replace the [JsonWidgetData] instead.
  @protected
  T memoizeModel<T extends JsonWidgetBuilderModel>(
    JsonWidgetRegistry registry,
    T Function() create,
  ) {
    final args = this.args;
    if (args is! Map || args.isEmpty) {
      return create();
    }

    final cached = _models[args];
    if (cached != null &&
        cached.type == type &&
        identical(cached.registry, registry) &&
        cached.model is T) {
      return cached.model as T;
    }

    if (!registry.usesDefaultArgProcessors || !_isStatic(args)) {
      return create();
    }

    final model = create();
    _models[args] = _MemoizedModel(
      model: model,
      registry: registry,
      type: type,
    );
    return model;
  }

  /// Forgets the memoized model for [args]. Call this after changing an args
  /// map in place, so the next build decodes it again.
  static void forgetModel(Object args) {
    _models[args] = null;
    _staticArgs[args] = null;
  }

  static bool _isStatic(Map args) =>
      _staticArgs[args] ??= !_containsExpression(args);

  /// Mirrors [MapArgProcessor]: nested widgets are processed by their own
  /// builders, so their args do not count.
  static bool _containsExpression(dynamic value) {
    if (value is String) {
      return _expression.hasMatch(value);
    }
    if (value is Map) {
      if (value['type'] != null && value['args'] != null) {
        return false;
      }
      for (final entry in value.entries) {
        if (_containsExpression(entry.key) ||
            _containsExpression(entry.value)) {
          return true;
        }
      }
      return false;
    }
    if (value is Iterable) {
      return value.any(_containsExpression);
    }
    return false;
  }

  /// Builds the widget.  If there are dynamic keys on the [data] object, and
  /// the widget is not a [PreferredSizeWidget], then the returned widget will
  /// be wrapped by a stateful widget that will rebuild if any of the dynamic
  /// args change in value.
  @nonVirtual
  Widget build({
    required ChildWidgetBuilder? childBuilder,
    required BuildContext context,
    required JsonWidgetData data,
  }) {
    late Widget result;

    if (preferredSizeWidget == true || data.jsonWidgetListenVariables.isEmpty) {
      result = _buildWidget(
        childBuilder: childBuilder,
        context: context,
        data: data,
      );
    } else {
      result = _JsonWidgetStateful(
        childBuilder: childBuilder,
        customBuilder: _buildWidget,
        data: data,
        key: ValueKey('json_widget_stateful.${data.jsonWidgetId}'),
      );
    }

    return result;
  }

  /// Custom builder that subclasses must override and implement to return the
  /// actual [Widget] to be placed on the tree.
  @visibleForOverriding
  Widget buildCustom({
    ChildWidgetBuilder? childBuilder,
    required BuildContext context,
    required JsonWidgetData data,
    Key? key,
  });

  Widget _buildWidget({
    required ChildWidgetBuilder? childBuilder,
    required BuildContext context,
    required JsonWidgetData data,
  }) {
    final key = ValueKey(data.jsonWidgetId);

    dynamic exception;
    StackTrace? stackTrace;
    Widget? widget;
    try {
      widget = buildCustom(
        childBuilder: childBuilder,
        context: context,
        data: data,
        key: key,
      );
    } catch (e, stack) {
      exception = e;
      stackTrace = stack;
    }

    if (widget == null) {
      final onBuildWidgetFailed = data.jsonWidgetRegistry.onBuildWidgetFailed;
      if (onBuildWidgetFailed != null) {
        widget = onBuildWidgetFailed(
          data: data,
          context: context,
          error: exception,
          stackTrace: stackTrace,
        );
      } else if (exception is HandledJsonWidgetException) {
        throw exception;
      } else {
        throw HandledJsonWidgetException(
          exception,
          data: data.toJson(),
          stackTrace: stackTrace,
        );
      }
    }

    if (childBuilder != null) {
      widget = childBuilder(context, widget);
    }

    return widget;
  }
}

class _JsonWidgetStateful extends StatefulWidget {
  const _JsonWidgetStateful({
    required this.childBuilder,
    required this.customBuilder,
    required this.data,
    super.key,
  });

  final ChildWidgetBuilder? childBuilder;
  final Widget? Function({
    required ChildWidgetBuilder childBuilder,
    required BuildContext context,
    required JsonWidgetData data,
  })
  customBuilder;
  final JsonWidgetData data;

  @override
  State createState() => _JsonWidgetStatefulState();
}

class _JsonWidgetStatefulState extends State<_JsonWidgetStateful> {
  static final Logger _logger = Logger('_JsonWidgetStatefulState');

  late JsonWidgetData _data;
  VoidCallback? _removeListener;

  @override
  void initState() {
    super.initState();

    _data = widget.data;
    _listen();
  }

  @override
  void didUpdateWidget(_JsonWidgetStateful oldWidget) {
    super.didUpdateWidget(oldWidget);

    _data = widget.data;
    if (!identical(
          oldWidget.data.jsonWidgetRegistry,
          widget.data.jsonWidgetRegistry,
        ) ||
        !setEquals(
          oldWidget.data.jsonWidgetListenVariables,
          widget.data.jsonWidgetListenVariables,
        )) {
      _removeListener?.call();
      _listen();
    }
  }

  @override
  void dispose() {
    _removeListener?.call();
    _removeListener = null;

    super.dispose();
  }

  void _listen() {
    _removeListener = _data.jsonWidgetRegistry.addValueListener(
      _data.jsonWidgetListenVariables,
      _onValueChanged,
    );
  }

  void _onValueChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget? result;
    try {
      result = _data.jsonWidgetBuilder().buildCustom(
        childBuilder: widget.childBuilder,
        context: context,
        data: _data,
        key: ValueKey(_data.jsonWidgetId),
      );

      if (widget.childBuilder != null) {
        result = widget.childBuilder!(context, result);
      }
    } catch (e, stack) {
      result = SingleChildScrollView(
        child: ErrorWidget.withDetails(
          message: '''
$e
$stack
''',
        ),
      );
      _logger.severe(
        'Error building widget: [${_data.jsonWidgetType}].',
        e,
        stack,
      );
    }
    return result;
  }
}

class _MemoizedModel {
  const _MemoizedModel({
    required this.model,
    required this.registry,
    required this.type,
  });

  final JsonWidgetBuilderModel model;
  final JsonWidgetRegistry registry;
  final String type;
}

abstract class JsonWidgetBuilderModel extends JsonClass {
  const JsonWidgetBuilderModel(this.args);

  final Map<String, dynamic> args;
}
