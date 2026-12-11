import 'dart:convert';
import 'dart:math';

import 'package:execution_timer/execution_timer.dart';
import 'package:flutter/foundation.dart';
import 'package:json_dynamic_widget/json_dynamic_widget.dart';
import 'package:logging/logging.dart';

class JsonWidgetData extends JsonClass {
  JsonWidgetData({
    this.jsonWidgetArgs,
    required this.jsonWidgetBuilder,
    Set<String>? jsonWidgetListenVariables,
    String? jsonWidgetId,
    JsonWidgetRegistry? jsonWidgetRegistry,
    required this.jsonWidgetType,
  }) : jsonWidgetListenVariables = jsonWidgetListenVariables ?? <String>{},
       jsonWidgetId = jsonWidgetId ?? const Uuid().v4(),
       jsonWidgetRegistry = jsonWidgetRegistry ?? JsonWidgetRegistry.instance;

  static final Logger _logger = Logger('JsonWidgetData');

  /// Prefix of ids generated when the JSON provides none.
  static const autoIdPrefix = '_auto:';

  static final _autoIds = Expando<Map<JsonWidgetRegistry, String>>(
    'JsonWidgetData.autoIds',
  );
  static int _autoIdCount = 0;

  /// Keeps generated ids unique across app runs and devices, since some are
  /// sent to servers, e.g. as form or frame ids.
  static final _autoIdSession = Random.secure()
      .nextInt(1 << 32)
      .toRadixString(36);

  final dynamic jsonWidgetArgs;
  final JsonWidgetBuilder Function() jsonWidgetBuilder;
  final String jsonWidgetType;
  final JsonWidgetRegistry jsonWidgetRegistry;
  final Set<String> jsonWidgetListenVariables;
  final String jsonWidgetId;

  /// Whether the id was given in the JSON or constructor, rather than
  /// generated.
  bool get hasProvidedId =>
      !jsonWidgetId.startsWith(autoIdPrefix) &&
      !Uuid.isValidUUID(fromString: jsonWidgetId);

  /// Decodes a JSON object into a dynamic widget.  The structure is the same
  /// for all dynamic widgets with the exception of the `args` value.  The
  /// `args` depends on the specific `type`.
  ///
  /// In the given JSON object, only the `child` or the `children` can be passed
  /// in; not both.  From an implementation perspective, there is no difference
  /// between passing in a `child` or a `children` with a single element, this
  /// will treat both of those identically.
  ///
  /// {
  ///   "type": "&lt;String>",
  ///   "args": "&lt;dynamic>",
  ///   "child": "&lt;JsonWidgetData>",
  ///   "children": "&lt;JsonWidgetData[]>",
  ///   "id": "&lt;String>""
  /// }
  /// ```
  static JsonWidgetData fromDynamic(
    dynamic map, {
    JsonWidgetRegistry? registry,
  }) {
    final result = maybeFromDynamic(map, registry: registry);
    if (result == null) {
      throw Exception(
        '[JsonWidgetData]: requested to parse from dynamic, but the input is null.',
      );
    }

    return result;
  }

  static List<JsonWidgetData> fromDynamicList(
    dynamic list, {
    JsonWidgetRegistry? registry,
  }) {
    final result = maybeFromDynamicList(list, registry: registry);
    if (result == null) {
      throw Exception(
        '[JsonWidgetData]: requested to parse from dynamic list, but the input is null.',
      );
    }

    return result;
  }

  /// Decodes a JSON object into a dynamic widget.  The structure is the same
  /// for all dynamic widgets with the exception of the `args` value.  The
  /// `args` depends on the specific `type`.
  ///
  /// ```json
  /// {
  ///   "type": "<String>"",
  ///   "args": "<dynamic>"",
  ///   "id": "<String>""
  /// }
  /// ```
  static JsonWidgetData? maybeFromDynamic(
    dynamic map, {
    JsonWidgetRegistry? registry,
  }) {
    JsonWidgetData? result;
    registry ??= JsonWidgetRegistry.instance;

    if (map is JsonWidgetData) {
      result = map;
    } else if (map != null) {
      try {
        final type = map['type'];
        final timer = kDebugMode
            ? ExecutionWatch(
                group: 'JsonWidgetData.fromDynamic',
                name: type,
                precision: TimerPrecision.microsecond,
              ).start()
            : null;
        try {
          if (type is! String) {
            throw HandledJsonWidgetException(
              'Unknown type encountered: [$type]',
              data: map,
            );
          }
          final builder = registry.getWidgetBuilder(type);
          final args = map['args'] as Map? ?? const {};
          final jsonWidgetListenVariables = _getListenVariables(map);

          // The validation needs to happen before we process the dynamic args
          // orelse there may be non-JSON compatible objects in the map which
          // will always fail validation.
          if (kDebugMode) {
            registry.validateBuilderSchema(
              type: type,
              value: args,
              validate: map.containsKey('args') ? true : false,
            );
          }

          result = JsonWidgetData(
            jsonWidgetArgs: map['args'] ?? {},
            jsonWidgetBuilder: () {
              return builder(args, registry: registry);
            },
            jsonWidgetListenVariables: jsonWidgetListenVariables,
            jsonWidgetId: map['id'] ?? _autoId(map, registry),
            jsonWidgetRegistry: registry,
            jsonWidgetType: type,
          );
        } finally {
          timer?.stop();
        }
      } catch (e, stack) {
        if (e is HandledJsonWidgetException) {
          rethrow;
        }
        var errorValue = map;
        if (errorValue is Map || errorValue is List) {
          errorValue = const JsonEncoder.withIndent('  ').convert(errorValue);
        }
        if (e is AssertionError) {
          throw HandledJsonWidgetException(e, data: errorValue);
        } else {
          _logger.severe(
            '''
*** WIDGET PARSE ERROR ***
$errorValue
''',
            e,
            stack,
          );
        }
        throw HandledJsonWidgetException(
          e,
          data: errorValue,
          stackTrace: stack,
        );
      }
    }

    return result;
  }

  /// Returns a parsed list from a dynamic [Iterable].  If the passed in [list]
  /// is `null` then this will return `null`.
  static List<JsonWidgetData>? maybeFromDynamicList(
    dynamic list, {
    JsonWidgetRegistry? registry,
  }) {
    List<JsonWidgetData>? result;

    if (list != null) {
      if (list is! Iterable) {
        throw Exception(
          '[JsonWidgetData] An unsupported type was passed in to "maybeFromDynamic": ${list.runtimeType}.',
        );
      }

      result = <JsonWidgetData>[];
      for (var map in list) {
        result.add(fromDynamic(map, registry: registry));
      }
    }

    return result;
  }

  /// Returns a unique id for a widget [map] without one. Parents parse their
  /// children again whenever they rebuild, so the id is kept per map and
  /// registry: the widget keeps its key, and so its state, while it is built
  /// from the same JSON, like a server provided id. Ids are unique because
  /// they also name registry values, page storage and visibility detectors.
  static String _autoId(Object map, JsonWidgetRegistry registry) {
    final ids = _autoIds[map] ??= <JsonWidgetRegistry, String>{};
    return ids[registry] ??= '$autoIdPrefix$_autoIdSession:${++_autoIdCount}';
  }

  /// Get listen variables directly from [map].
  /// Changing the value of listen variables is causing [JsonWidgetData] to be
  /// rebuilt. Defining them in [map] is also stopping [ArgProcessor] from
  /// calculating the listen variables during processing.
  static Set<String> _getListenVariables(dynamic map) {
    final jsonWidgetListenVariables = <String>{};

    final listen = map?['listen'];
    if (listen is Iterable) {
      jsonWidgetListenVariables.addAll(List<String>.from(listen));
    }
    return jsonWidgetListenVariables;
  }

  /// Convenience method that can build the widget this data object represents.
  /// This is the equilivant of calling: [builder.build] and passing this in as
  /// the [data] parameter.
  Widget build({
    ChildWidgetBuilder? childBuilder,
    required BuildContext context,
    JsonWidgetRegistry? registry,
  }) {
    return jsonWidgetBuilder().build(
      childBuilder: childBuilder,
      context: context,
      data: copyWith(jsonWidgetRegistry: registry),
    );
  }

  JsonWidgetData copyWith({
    dynamic jsonWidgetArgs,
    JsonWidgetBuilder? jsonWidgetBuilder,
    Set<String>? jsonWidgetListenVariables,
    String? jsonWidgetId,
    JsonWidgetRegistry? jsonWidgetRegistry,
    String? jsonWidgetType,
  }) => JsonWidgetData(
    jsonWidgetArgs: jsonWidgetArgs ?? this.jsonWidgetArgs,
    jsonWidgetBuilder:
        jsonWidgetBuilder as JsonWidgetBuilder Function()? ??
        this.jsonWidgetBuilder,
    jsonWidgetListenVariables:
        jsonWidgetListenVariables ?? this.jsonWidgetListenVariables,
    jsonWidgetId: jsonWidgetId ?? this.jsonWidgetId,
    jsonWidgetRegistry: jsonWidgetRegistry ?? this.jsonWidgetRegistry,
    jsonWidgetType: jsonWidgetType ?? this.jsonWidgetType,
  );

  @override
  Map<String, dynamic> toJson() {
    final jsonWidgetArgs = this.jsonWidgetArgs;

    return JsonClass.removeNull({
      'type': jsonWidgetType,
      // Skips generated and derived ids to avoid spamming the emitted JSON
      'id': hasProvidedId ? jsonWidgetId : null,
      'listen': jsonWidgetListenVariables.isEmpty
          ? null
          : List<String>.from(jsonWidgetListenVariables),
      'args': jsonWidgetArgs is JsonClass
          ? jsonWidgetArgs.toJson()
          : jsonWidgetArgs,
    });
  }
}
