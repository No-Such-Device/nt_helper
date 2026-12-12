// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'disting_cubit.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$Slot implements DiagnosticableTreeMixin {

 Algorithm get algorithm; RoutingInfo get routing; ParameterPages get pages; List<ParameterInfo> get parameters; List<ParameterValue> get values; List<ParameterEnumStrings> get enums; List<Mapping> get mappings; List<ParameterValueString> get valueStrings;/// Required hydration responses that were read directly from the manager.
/// Ordinary refresh may still install fallback data with these set false;
/// strict respecification hydration requires all three to be true.
 bool get parameterCountFromDevice; bool get parameterPagesFromDevice; bool get parameterValuesFromDevice;/// Output mode usage map: parameter number -> list of affected parameter numbers
/// Populated from SysEx 0x55 responses (Story 7.4)
 Map<int, List<int>> get outputModeMap;
/// Create a copy of Slot
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SlotCopyWith<Slot> get copyWith => _$SlotCopyWithImpl<Slot>(this as Slot, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
  final _this = this as Slot;
  properties
    ..add(DiagnosticsProperty('type', 'Slot'))
    ..add(DiagnosticsProperty('algorithm', _this.algorithm))..add(DiagnosticsProperty('routing', _this.routing))..add(DiagnosticsProperty('pages', _this.pages))..add(DiagnosticsProperty('parameters', _this.parameters))..add(DiagnosticsProperty('values', _this.values))..add(DiagnosticsProperty('enums', _this.enums))..add(DiagnosticsProperty('mappings', _this.mappings))..add(DiagnosticsProperty('valueStrings', _this.valueStrings))..add(DiagnosticsProperty('parameterCountFromDevice', _this.parameterCountFromDevice))..add(DiagnosticsProperty('parameterPagesFromDevice', _this.parameterPagesFromDevice))..add(DiagnosticsProperty('parameterValuesFromDevice', _this.parameterValuesFromDevice))..add(DiagnosticsProperty('outputModeMap', _this.outputModeMap));
}

@override
bool operator ==(Object other) {
  final _this = this as Slot;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Slot&&(identical(other.algorithm, _this.algorithm) || other.algorithm == _this.algorithm)&&(identical(other.routing, _this.routing) || other.routing == _this.routing)&&(identical(other.pages, _this.pages) || other.pages == _this.pages)&&const DeepCollectionEquality().equals(other.parameters, _this.parameters)&&const DeepCollectionEquality().equals(other.values, _this.values)&&const DeepCollectionEquality().equals(other.enums, _this.enums)&&const DeepCollectionEquality().equals(other.mappings, _this.mappings)&&const DeepCollectionEquality().equals(other.valueStrings, _this.valueStrings)&&(identical(other.parameterCountFromDevice, _this.parameterCountFromDevice) || other.parameterCountFromDevice == _this.parameterCountFromDevice)&&(identical(other.parameterPagesFromDevice, _this.parameterPagesFromDevice) || other.parameterPagesFromDevice == _this.parameterPagesFromDevice)&&(identical(other.parameterValuesFromDevice, _this.parameterValuesFromDevice) || other.parameterValuesFromDevice == _this.parameterValuesFromDevice)&&const DeepCollectionEquality().equals(other.outputModeMap, _this.outputModeMap));
}


@override
int get hashCode {
  final _this = this as Slot;
  return Object.hash(runtimeType,_this.algorithm,_this.routing,_this.pages,const DeepCollectionEquality().hash(_this.parameters),const DeepCollectionEquality().hash(_this.values),const DeepCollectionEquality().hash(_this.enums),const DeepCollectionEquality().hash(_this.mappings),const DeepCollectionEquality().hash(_this.valueStrings),_this.parameterCountFromDevice,_this.parameterPagesFromDevice,_this.parameterValuesFromDevice,const DeepCollectionEquality().hash(_this.outputModeMap));
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
  final _this = this as Slot;
  return 'Slot(algorithm: ${_this.algorithm}, routing: ${_this.routing}, pages: ${_this.pages}, parameters: ${_this.parameters}, values: ${_this.values}, enums: ${_this.enums}, mappings: ${_this.mappings}, valueStrings: ${_this.valueStrings}, parameterCountFromDevice: ${_this.parameterCountFromDevice}, parameterPagesFromDevice: ${_this.parameterPagesFromDevice}, parameterValuesFromDevice: ${_this.parameterValuesFromDevice}, outputModeMap: ${_this.outputModeMap})';
}


}

/// @nodoc
abstract mixin class $SlotCopyWith<$Res>  {
  factory $SlotCopyWith(Slot value, $Res Function(Slot) _then) = _$SlotCopyWithImpl;
@useResult
$Res call({
 Algorithm algorithm, RoutingInfo routing, ParameterPages pages, List<ParameterInfo> parameters, List<ParameterValue> values, List<ParameterEnumStrings> enums, List<Mapping> mappings, List<ParameterValueString> valueStrings, bool parameterCountFromDevice, bool parameterPagesFromDevice, bool parameterValuesFromDevice, Map<int, List<int>> outputModeMap
});




}
/// @nodoc
class _$SlotCopyWithImpl<$Res>
    implements $SlotCopyWith<$Res> {
  _$SlotCopyWithImpl(this._self, this._then);

  final Slot _self;
  final $Res Function(Slot) _then;

/// Create a copy of Slot
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? algorithm = null,Object? routing = null,Object? pages = null,Object? parameters = null,Object? values = null,Object? enums = null,Object? mappings = null,Object? valueStrings = null,Object? parameterCountFromDevice = null,Object? parameterPagesFromDevice = null,Object? parameterValuesFromDevice = null,Object? outputModeMap = null,}) {
  return _then(Slot(
algorithm: null == algorithm ? _self.algorithm : algorithm // ignore: cast_nullable_to_non_nullable
as Algorithm,routing: null == routing ? _self.routing : routing // ignore: cast_nullable_to_non_nullable
as RoutingInfo,pages: null == pages ? _self.pages : pages // ignore: cast_nullable_to_non_nullable
as ParameterPages,parameters: null == parameters ? _self.parameters : parameters // ignore: cast_nullable_to_non_nullable
as List<ParameterInfo>,values: null == values ? _self.values : values // ignore: cast_nullable_to_non_nullable
as List<ParameterValue>,enums: null == enums ? _self.enums : enums // ignore: cast_nullable_to_non_nullable
as List<ParameterEnumStrings>,mappings: null == mappings ? _self.mappings : mappings // ignore: cast_nullable_to_non_nullable
as List<Mapping>,valueStrings: null == valueStrings ? _self.valueStrings : valueStrings // ignore: cast_nullable_to_non_nullable
as List<ParameterValueString>,parameterCountFromDevice: null == parameterCountFromDevice ? _self.parameterCountFromDevice : parameterCountFromDevice // ignore: cast_nullable_to_non_nullable
as bool,parameterPagesFromDevice: null == parameterPagesFromDevice ? _self.parameterPagesFromDevice : parameterPagesFromDevice // ignore: cast_nullable_to_non_nullable
as bool,parameterValuesFromDevice: null == parameterValuesFromDevice ? _self.parameterValuesFromDevice : parameterValuesFromDevice // ignore: cast_nullable_to_non_nullable
as bool,outputModeMap: null == outputModeMap ? _self.outputModeMap : outputModeMap // ignore: cast_nullable_to_non_nullable
as Map<int, List<int>>,
  ));
}

}


/// Adds pattern-matching-related methods to [Slot].
extension SlotPatterns on Slot {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _Slot value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _Slot() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _Slot value)  $default,){
final _that = this;
switch (_that) {
case _Slot():
return $default(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _Slot value)?  $default,){
final _that = this;
switch (_that) {
case _Slot() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( Algorithm algorithm,  RoutingInfo routing,  ParameterPages pages,  List<ParameterInfo> parameters,  List<ParameterValue> values,  List<ParameterEnumStrings> enums,  List<Mapping> mappings,  List<ParameterValueString> valueStrings,  bool parameterCountFromDevice,  bool parameterPagesFromDevice,  bool parameterValuesFromDevice,  Map<int, List<int>> outputModeMap)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _Slot() when $default != null:
return $default(_that.algorithm,_that.routing,_that.pages,_that.parameters,_that.values,_that.enums,_that.mappings,_that.valueStrings,_that.parameterCountFromDevice,_that.parameterPagesFromDevice,_that.parameterValuesFromDevice,_that.outputModeMap);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( Algorithm algorithm,  RoutingInfo routing,  ParameterPages pages,  List<ParameterInfo> parameters,  List<ParameterValue> values,  List<ParameterEnumStrings> enums,  List<Mapping> mappings,  List<ParameterValueString> valueStrings,  bool parameterCountFromDevice,  bool parameterPagesFromDevice,  bool parameterValuesFromDevice,  Map<int, List<int>> outputModeMap)  $default,) {final _that = this;
switch (_that) {
case _Slot():
return $default(_that.algorithm,_that.routing,_that.pages,_that.parameters,_that.values,_that.enums,_that.mappings,_that.valueStrings,_that.parameterCountFromDevice,_that.parameterPagesFromDevice,_that.parameterValuesFromDevice,_that.outputModeMap);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( Algorithm algorithm,  RoutingInfo routing,  ParameterPages pages,  List<ParameterInfo> parameters,  List<ParameterValue> values,  List<ParameterEnumStrings> enums,  List<Mapping> mappings,  List<ParameterValueString> valueStrings,  bool parameterCountFromDevice,  bool parameterPagesFromDevice,  bool parameterValuesFromDevice,  Map<int, List<int>> outputModeMap)?  $default,) {final _that = this;
switch (_that) {
case _Slot() when $default != null:
return $default(_that.algorithm,_that.routing,_that.pages,_that.parameters,_that.values,_that.enums,_that.mappings,_that.valueStrings,_that.parameterCountFromDevice,_that.parameterPagesFromDevice,_that.parameterValuesFromDevice,_that.outputModeMap);case _:
  return null;

}
}

}

/// @nodoc


class _Slot with DiagnosticableTreeMixin implements Slot {
  const _Slot({required this.algorithm, required this.routing, required this.pages, required  List<ParameterInfo> parameters, required  List<ParameterValue> values, required  List<ParameterEnumStrings> enums, required  List<Mapping> mappings, required  List<ParameterValueString> valueStrings, this.parameterCountFromDevice = false, this.parameterPagesFromDevice = false, this.parameterValuesFromDevice = false,  Map<int, List<int>> outputModeMap = const {}}): _parameters = parameters,_values = values,_enums = enums,_mappings = mappings,_valueStrings = valueStrings,_outputModeMap = outputModeMap;
  

@override final  Algorithm algorithm;
@override final  RoutingInfo routing;
@override final  ParameterPages pages;
 final  List<ParameterInfo> _parameters;
@override List<ParameterInfo> get parameters {
  if (_parameters is EqualUnmodifiableListView) return _parameters;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_parameters);
}

 final  List<ParameterValue> _values;
@override List<ParameterValue> get values {
  if (_values is EqualUnmodifiableListView) return _values;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_values);
}

 final  List<ParameterEnumStrings> _enums;
@override List<ParameterEnumStrings> get enums {
  if (_enums is EqualUnmodifiableListView) return _enums;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_enums);
}

 final  List<Mapping> _mappings;
@override List<Mapping> get mappings {
  if (_mappings is EqualUnmodifiableListView) return _mappings;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_mappings);
}

 final  List<ParameterValueString> _valueStrings;
@override List<ParameterValueString> get valueStrings {
  if (_valueStrings is EqualUnmodifiableListView) return _valueStrings;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_valueStrings);
}

/// Required hydration responses that were read directly from the manager.
/// Ordinary refresh may still install fallback data with these set false;
/// strict respecification hydration requires all three to be true.
@override@JsonKey() final  bool parameterCountFromDevice;
@override@JsonKey() final  bool parameterPagesFromDevice;
@override@JsonKey() final  bool parameterValuesFromDevice;
/// Output mode usage map: parameter number -> list of affected parameter numbers
/// Populated from SysEx 0x55 responses (Story 7.4)
 final  Map<int, List<int>> _outputModeMap;
/// Output mode usage map: parameter number -> list of affected parameter numbers
/// Populated from SysEx 0x55 responses (Story 7.4)
@override@JsonKey() Map<int, List<int>> get outputModeMap {
  if (_outputModeMap is EqualUnmodifiableMapView) return _outputModeMap;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableMapView(_outputModeMap);
}


/// Create a copy of Slot
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$SlotCopyWith<_Slot> get copyWith => __$SlotCopyWithImpl<_Slot>(this, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'Slot'))
    ..add(DiagnosticsProperty('algorithm', algorithm))..add(DiagnosticsProperty('routing', routing))..add(DiagnosticsProperty('pages', pages))..add(DiagnosticsProperty('parameters', parameters))..add(DiagnosticsProperty('values', values))..add(DiagnosticsProperty('enums', enums))..add(DiagnosticsProperty('mappings', mappings))..add(DiagnosticsProperty('valueStrings', valueStrings))..add(DiagnosticsProperty('parameterCountFromDevice', parameterCountFromDevice))..add(DiagnosticsProperty('parameterPagesFromDevice', parameterPagesFromDevice))..add(DiagnosticsProperty('parameterValuesFromDevice', parameterValuesFromDevice))..add(DiagnosticsProperty('outputModeMap', outputModeMap));
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _Slot&&(identical(other.algorithm, algorithm) || other.algorithm == algorithm)&&(identical(other.routing, routing) || other.routing == routing)&&(identical(other.pages, pages) || other.pages == pages)&&const DeepCollectionEquality().equals(other.parameters, _parameters)&&const DeepCollectionEquality().equals(other.values, _values)&&const DeepCollectionEquality().equals(other.enums, _enums)&&const DeepCollectionEquality().equals(other.mappings, _mappings)&&const DeepCollectionEquality().equals(other.valueStrings, _valueStrings)&&(identical(other.parameterCountFromDevice, parameterCountFromDevice) || other.parameterCountFromDevice == parameterCountFromDevice)&&(identical(other.parameterPagesFromDevice, parameterPagesFromDevice) || other.parameterPagesFromDevice == parameterPagesFromDevice)&&(identical(other.parameterValuesFromDevice, parameterValuesFromDevice) || other.parameterValuesFromDevice == parameterValuesFromDevice)&&const DeepCollectionEquality().equals(other.outputModeMap, _outputModeMap));
}


@override
int get hashCode {
    return Object.hash(runtimeType,algorithm,routing,pages,const DeepCollectionEquality().hash(_parameters),const DeepCollectionEquality().hash(_values),const DeepCollectionEquality().hash(_enums),const DeepCollectionEquality().hash(_mappings),const DeepCollectionEquality().hash(_valueStrings),parameterCountFromDevice,parameterPagesFromDevice,parameterValuesFromDevice,const DeepCollectionEquality().hash(_outputModeMap));
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'Slot(algorithm: $algorithm, routing: $routing, pages: $pages, parameters: $parameters, values: $values, enums: $enums, mappings: $mappings, valueStrings: $valueStrings, parameterCountFromDevice: $parameterCountFromDevice, parameterPagesFromDevice: $parameterPagesFromDevice, parameterValuesFromDevice: $parameterValuesFromDevice, outputModeMap: $outputModeMap)';
}


}

/// @nodoc
abstract mixin class _$SlotCopyWith<$Res> implements $SlotCopyWith<$Res> {
  factory _$SlotCopyWith(_Slot value, $Res Function(_Slot) _then) = __$SlotCopyWithImpl;
@override @useResult
$Res call({
 Algorithm algorithm, RoutingInfo routing, ParameterPages pages, List<ParameterInfo> parameters, List<ParameterValue> values, List<ParameterEnumStrings> enums, List<Mapping> mappings, List<ParameterValueString> valueStrings, bool parameterCountFromDevice, bool parameterPagesFromDevice, bool parameterValuesFromDevice, Map<int, List<int>> outputModeMap
});




}
/// @nodoc
class __$SlotCopyWithImpl<$Res>
    implements _$SlotCopyWith<$Res> {
  __$SlotCopyWithImpl(this._self, this._then);

  final _Slot _self;
  final $Res Function(_Slot) _then;

/// Create a copy of Slot
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? algorithm = null,Object? routing = null,Object? pages = null,Object? parameters = null,Object? values = null,Object? enums = null,Object? mappings = null,Object? valueStrings = null,Object? parameterCountFromDevice = null,Object? parameterPagesFromDevice = null,Object? parameterValuesFromDevice = null,Object? outputModeMap = null,}) {
  return _then(_Slot(
algorithm: null == algorithm ? _self.algorithm : algorithm // ignore: cast_nullable_to_non_nullable
as Algorithm,routing: null == routing ? _self.routing : routing // ignore: cast_nullable_to_non_nullable
as RoutingInfo,pages: null == pages ? _self.pages : pages // ignore: cast_nullable_to_non_nullable
as ParameterPages,parameters: null == parameters ? _self._parameters : parameters // ignore: cast_nullable_to_non_nullable
as List<ParameterInfo>,values: null == values ? _self._values : values // ignore: cast_nullable_to_non_nullable
as List<ParameterValue>,enums: null == enums ? _self._enums : enums // ignore: cast_nullable_to_non_nullable
as List<ParameterEnumStrings>,mappings: null == mappings ? _self._mappings : mappings // ignore: cast_nullable_to_non_nullable
as List<Mapping>,valueStrings: null == valueStrings ? _self._valueStrings : valueStrings // ignore: cast_nullable_to_non_nullable
as List<ParameterValueString>,parameterCountFromDevice: null == parameterCountFromDevice ? _self.parameterCountFromDevice : parameterCountFromDevice // ignore: cast_nullable_to_non_nullable
as bool,parameterPagesFromDevice: null == parameterPagesFromDevice ? _self.parameterPagesFromDevice : parameterPagesFromDevice // ignore: cast_nullable_to_non_nullable
as bool,parameterValuesFromDevice: null == parameterValuesFromDevice ? _self.parameterValuesFromDevice : parameterValuesFromDevice // ignore: cast_nullable_to_non_nullable
as bool,outputModeMap: null == outputModeMap ? _self._outputModeMap : outputModeMap // ignore: cast_nullable_to_non_nullable
as Map<int, List<int>>,
  ));
}


}

/// @nodoc
mixin _$MappedParameter implements DiagnosticableTreeMixin {

 ParameterInfo get parameter; ParameterValue get value; ParameterEnumStrings get enums; ParameterValueString get valueString; Mapping get mapping; Algorithm get algorithm;
/// Create a copy of MappedParameter
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MappedParameterCopyWith<MappedParameter> get copyWith => _$MappedParameterCopyWithImpl<MappedParameter>(this as MappedParameter, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
  final _this = this as MappedParameter;
  properties
    ..add(DiagnosticsProperty('type', 'MappedParameter'))
    ..add(DiagnosticsProperty('parameter', _this.parameter))..add(DiagnosticsProperty('value', _this.value))..add(DiagnosticsProperty('enums', _this.enums))..add(DiagnosticsProperty('valueString', _this.valueString))..add(DiagnosticsProperty('mapping', _this.mapping))..add(DiagnosticsProperty('algorithm', _this.algorithm));
}

@override
bool operator ==(Object other) {
  final _this = this as MappedParameter;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MappedParameter&&(identical(other.parameter, _this.parameter) || other.parameter == _this.parameter)&&(identical(other.value, _this.value) || other.value == _this.value)&&(identical(other.enums, _this.enums) || other.enums == _this.enums)&&(identical(other.valueString, _this.valueString) || other.valueString == _this.valueString)&&(identical(other.mapping, _this.mapping) || other.mapping == _this.mapping)&&(identical(other.algorithm, _this.algorithm) || other.algorithm == _this.algorithm));
}


@override
int get hashCode {
  final _this = this as MappedParameter;
  return Object.hash(runtimeType,_this.parameter,_this.value,_this.enums,_this.valueString,_this.mapping,_this.algorithm);
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
  final _this = this as MappedParameter;
  return 'MappedParameter(parameter: ${_this.parameter}, value: ${_this.value}, enums: ${_this.enums}, valueString: ${_this.valueString}, mapping: ${_this.mapping}, algorithm: ${_this.algorithm})';
}


}

/// @nodoc
abstract mixin class $MappedParameterCopyWith<$Res>  {
  factory $MappedParameterCopyWith(MappedParameter value, $Res Function(MappedParameter) _then) = _$MappedParameterCopyWithImpl;
@useResult
$Res call({
 ParameterInfo parameter, ParameterValue value, ParameterEnumStrings enums, ParameterValueString valueString, Mapping mapping, Algorithm algorithm
});




}
/// @nodoc
class _$MappedParameterCopyWithImpl<$Res>
    implements $MappedParameterCopyWith<$Res> {
  _$MappedParameterCopyWithImpl(this._self, this._then);

  final MappedParameter _self;
  final $Res Function(MappedParameter) _then;

/// Create a copy of MappedParameter
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? parameter = null,Object? value = null,Object? enums = null,Object? valueString = null,Object? mapping = null,Object? algorithm = null,}) {
  return _then(MappedParameter(
parameter: null == parameter ? _self.parameter : parameter // ignore: cast_nullable_to_non_nullable
as ParameterInfo,value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as ParameterValue,enums: null == enums ? _self.enums : enums // ignore: cast_nullable_to_non_nullable
as ParameterEnumStrings,valueString: null == valueString ? _self.valueString : valueString // ignore: cast_nullable_to_non_nullable
as ParameterValueString,mapping: null == mapping ? _self.mapping : mapping // ignore: cast_nullable_to_non_nullable
as Mapping,algorithm: null == algorithm ? _self.algorithm : algorithm // ignore: cast_nullable_to_non_nullable
as Algorithm,
  ));
}

}


/// Adds pattern-matching-related methods to [MappedParameter].
extension MappedParameterPatterns on MappedParameter {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _MappedParameter value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _MappedParameter() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _MappedParameter value)  $default,){
final _that = this;
switch (_that) {
case _MappedParameter():
return $default(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _MappedParameter value)?  $default,){
final _that = this;
switch (_that) {
case _MappedParameter() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( ParameterInfo parameter,  ParameterValue value,  ParameterEnumStrings enums,  ParameterValueString valueString,  Mapping mapping,  Algorithm algorithm)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _MappedParameter() when $default != null:
return $default(_that.parameter,_that.value,_that.enums,_that.valueString,_that.mapping,_that.algorithm);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( ParameterInfo parameter,  ParameterValue value,  ParameterEnumStrings enums,  ParameterValueString valueString,  Mapping mapping,  Algorithm algorithm)  $default,) {final _that = this;
switch (_that) {
case _MappedParameter():
return $default(_that.parameter,_that.value,_that.enums,_that.valueString,_that.mapping,_that.algorithm);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( ParameterInfo parameter,  ParameterValue value,  ParameterEnumStrings enums,  ParameterValueString valueString,  Mapping mapping,  Algorithm algorithm)?  $default,) {final _that = this;
switch (_that) {
case _MappedParameter() when $default != null:
return $default(_that.parameter,_that.value,_that.enums,_that.valueString,_that.mapping,_that.algorithm);case _:
  return null;

}
}

}

/// @nodoc


class _MappedParameter with DiagnosticableTreeMixin implements MappedParameter {
  const _MappedParameter({required this.parameter, required this.value, required this.enums, required this.valueString, required this.mapping, required this.algorithm});
  

@override final  ParameterInfo parameter;
@override final  ParameterValue value;
@override final  ParameterEnumStrings enums;
@override final  ParameterValueString valueString;
@override final  Mapping mapping;
@override final  Algorithm algorithm;

/// Create a copy of MappedParameter
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$MappedParameterCopyWith<_MappedParameter> get copyWith => __$MappedParameterCopyWithImpl<_MappedParameter>(this, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'MappedParameter'))
    ..add(DiagnosticsProperty('parameter', parameter))..add(DiagnosticsProperty('value', value))..add(DiagnosticsProperty('enums', enums))..add(DiagnosticsProperty('valueString', valueString))..add(DiagnosticsProperty('mapping', mapping))..add(DiagnosticsProperty('algorithm', algorithm));
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _MappedParameter&&(identical(other.parameter, parameter) || other.parameter == parameter)&&(identical(other.value, value) || other.value == value)&&(identical(other.enums, enums) || other.enums == enums)&&(identical(other.valueString, valueString) || other.valueString == valueString)&&(identical(other.mapping, mapping) || other.mapping == mapping)&&(identical(other.algorithm, algorithm) || other.algorithm == algorithm));
}


@override
int get hashCode {
    return Object.hash(runtimeType,parameter,value,enums,valueString,mapping,algorithm);
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'MappedParameter(parameter: $parameter, value: $value, enums: $enums, valueString: $valueString, mapping: $mapping, algorithm: $algorithm)';
}


}

/// @nodoc
abstract mixin class _$MappedParameterCopyWith<$Res> implements $MappedParameterCopyWith<$Res> {
  factory _$MappedParameterCopyWith(_MappedParameter value, $Res Function(_MappedParameter) _then) = __$MappedParameterCopyWithImpl;
@override @useResult
$Res call({
 ParameterInfo parameter, ParameterValue value, ParameterEnumStrings enums, ParameterValueString valueString, Mapping mapping, Algorithm algorithm
});




}
/// @nodoc
class __$MappedParameterCopyWithImpl<$Res>
    implements _$MappedParameterCopyWith<$Res> {
  __$MappedParameterCopyWithImpl(this._self, this._then);

  final _MappedParameter _self;
  final $Res Function(_MappedParameter) _then;

/// Create a copy of MappedParameter
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? parameter = null,Object? value = null,Object? enums = null,Object? valueString = null,Object? mapping = null,Object? algorithm = null,}) {
  return _then(_MappedParameter(
parameter: null == parameter ? _self.parameter : parameter // ignore: cast_nullable_to_non_nullable
as ParameterInfo,value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as ParameterValue,enums: null == enums ? _self.enums : enums // ignore: cast_nullable_to_non_nullable
as ParameterEnumStrings,valueString: null == valueString ? _self.valueString : valueString // ignore: cast_nullable_to_non_nullable
as ParameterValueString,mapping: null == mapping ? _self.mapping : mapping // ignore: cast_nullable_to_non_nullable
as Mapping,algorithm: null == algorithm ? _self.algorithm : algorithm // ignore: cast_nullable_to_non_nullable
as Algorithm,
  ));
}


}

/// @nodoc
mixin _$DistingState implements DiagnosticableTreeMixin {




@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'DistingState'))
    ;
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is DistingState);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'DistingState()';
}


}

/// @nodoc
class $DistingStateCopyWith<$Res>  {
$DistingStateCopyWith(DistingState _, $Res Function(DistingState) __);
}


/// Adds pattern-matching-related methods to [DistingState].
extension DistingStatePatterns on DistingState {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( DistingStateInitial value)?  initial,TResult Function( DistingStateSelectDevice value)?  selectDevice,TResult Function( DistingStateConnected value)?  connected,TResult Function( DistingStateSynchronized value)?  synchronized,required TResult orElse(),}){
final _that = this;
switch (_that) {
case DistingStateInitial() when initial != null:
return initial(_that);case DistingStateSelectDevice() when selectDevice != null:
return selectDevice(_that);case DistingStateConnected() when connected != null:
return connected(_that);case DistingStateSynchronized() when synchronized != null:
return synchronized(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( DistingStateInitial value)  initial,required TResult Function( DistingStateSelectDevice value)  selectDevice,required TResult Function( DistingStateConnected value)  connected,required TResult Function( DistingStateSynchronized value)  synchronized,}){
final _that = this;
switch (_that) {
case DistingStateInitial():
return initial(_that);case DistingStateSelectDevice():
return selectDevice(_that);case DistingStateConnected():
return connected(_that);case DistingStateSynchronized():
return synchronized(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( DistingStateInitial value)?  initial,TResult? Function( DistingStateSelectDevice value)?  selectDevice,TResult? Function( DistingStateConnected value)?  connected,TResult? Function( DistingStateSynchronized value)?  synchronized,}){
final _that = this;
switch (_that) {
case DistingStateInitial() when initial != null:
return initial(_that);case DistingStateSelectDevice() when selectDevice != null:
return selectDevice(_that);case DistingStateConnected() when connected != null:
return connected(_that);case DistingStateSynchronized() when synchronized != null:
return synchronized(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  initial,TResult Function( List<MidiDevice> inputDevices,  List<MidiDevice> outputDevices,  bool canWorkOffline,  MidiDevice? selectedInputDevice,  MidiDevice? selectedOutputDevice,  int selectedSysExId,  DistingConnectionMode connectionMode,  String bridgeUrl,  String bridgeToken,  List<BridgeNtInfo> bridgeNts,  String? selectedBridgeNtName,  bool bridgeLoading,  bool bridgeConnecting,  String? bridgeError)?  selectDevice,TResult Function( IDistingMidiManager disting,  MidiDevice? inputDevice,  MidiDevice? outputDevice,  BridgeNtInfo? bridgeNt,  String? bridgeUrl,  bool offline,  bool loading,  String? syncStatus,  double? syncProgress)?  connected,TResult Function( IDistingMidiManager disting,  String distingVersion,  FirmwareVersion firmwareVersion,  DeviceIoProfile deviceIoProfile,  String presetName,  List<AlgorithmInfo> algorithms,  List<Slot> slots,  List<String> unitStrings,  MidiDevice? inputDevice,  MidiDevice? outputDevice,  BridgeNtInfo? bridgeNt,  String? bridgeUrl,  bool loading,  bool offline,  Uint8List? screenshot,  bool demo,  VideoStreamState? videoStream,  FirmwareRelease? availableFirmwareUpdate,  List<PerformancePageItem> perfPageItems,  bool isDirty,  String? renameConfirmationName,  bool algorithmLibraryLoading,  String? algorithmLibraryError)?  synchronized,required TResult orElse(),}) {final _that = this;
switch (_that) {
case DistingStateInitial() when initial != null:
return initial();case DistingStateSelectDevice() when selectDevice != null:
return selectDevice(_that.inputDevices,_that.outputDevices,_that.canWorkOffline,_that.selectedInputDevice,_that.selectedOutputDevice,_that.selectedSysExId,_that.connectionMode,_that.bridgeUrl,_that.bridgeToken,_that.bridgeNts,_that.selectedBridgeNtName,_that.bridgeLoading,_that.bridgeConnecting,_that.bridgeError);case DistingStateConnected() when connected != null:
return connected(_that.disting,_that.inputDevice,_that.outputDevice,_that.bridgeNt,_that.bridgeUrl,_that.offline,_that.loading,_that.syncStatus,_that.syncProgress);case DistingStateSynchronized() when synchronized != null:
return synchronized(_that.disting,_that.distingVersion,_that.firmwareVersion,_that.deviceIoProfile,_that.presetName,_that.algorithms,_that.slots,_that.unitStrings,_that.inputDevice,_that.outputDevice,_that.bridgeNt,_that.bridgeUrl,_that.loading,_that.offline,_that.screenshot,_that.demo,_that.videoStream,_that.availableFirmwareUpdate,_that.perfPageItems,_that.isDirty,_that.renameConfirmationName,_that.algorithmLibraryLoading,_that.algorithmLibraryError);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  initial,required TResult Function( List<MidiDevice> inputDevices,  List<MidiDevice> outputDevices,  bool canWorkOffline,  MidiDevice? selectedInputDevice,  MidiDevice? selectedOutputDevice,  int selectedSysExId,  DistingConnectionMode connectionMode,  String bridgeUrl,  String bridgeToken,  List<BridgeNtInfo> bridgeNts,  String? selectedBridgeNtName,  bool bridgeLoading,  bool bridgeConnecting,  String? bridgeError)  selectDevice,required TResult Function( IDistingMidiManager disting,  MidiDevice? inputDevice,  MidiDevice? outputDevice,  BridgeNtInfo? bridgeNt,  String? bridgeUrl,  bool offline,  bool loading,  String? syncStatus,  double? syncProgress)  connected,required TResult Function( IDistingMidiManager disting,  String distingVersion,  FirmwareVersion firmwareVersion,  DeviceIoProfile deviceIoProfile,  String presetName,  List<AlgorithmInfo> algorithms,  List<Slot> slots,  List<String> unitStrings,  MidiDevice? inputDevice,  MidiDevice? outputDevice,  BridgeNtInfo? bridgeNt,  String? bridgeUrl,  bool loading,  bool offline,  Uint8List? screenshot,  bool demo,  VideoStreamState? videoStream,  FirmwareRelease? availableFirmwareUpdate,  List<PerformancePageItem> perfPageItems,  bool isDirty,  String? renameConfirmationName,  bool algorithmLibraryLoading,  String? algorithmLibraryError)  synchronized,}) {final _that = this;
switch (_that) {
case DistingStateInitial():
return initial();case DistingStateSelectDevice():
return selectDevice(_that.inputDevices,_that.outputDevices,_that.canWorkOffline,_that.selectedInputDevice,_that.selectedOutputDevice,_that.selectedSysExId,_that.connectionMode,_that.bridgeUrl,_that.bridgeToken,_that.bridgeNts,_that.selectedBridgeNtName,_that.bridgeLoading,_that.bridgeConnecting,_that.bridgeError);case DistingStateConnected():
return connected(_that.disting,_that.inputDevice,_that.outputDevice,_that.bridgeNt,_that.bridgeUrl,_that.offline,_that.loading,_that.syncStatus,_that.syncProgress);case DistingStateSynchronized():
return synchronized(_that.disting,_that.distingVersion,_that.firmwareVersion,_that.deviceIoProfile,_that.presetName,_that.algorithms,_that.slots,_that.unitStrings,_that.inputDevice,_that.outputDevice,_that.bridgeNt,_that.bridgeUrl,_that.loading,_that.offline,_that.screenshot,_that.demo,_that.videoStream,_that.availableFirmwareUpdate,_that.perfPageItems,_that.isDirty,_that.renameConfirmationName,_that.algorithmLibraryLoading,_that.algorithmLibraryError);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  initial,TResult? Function( List<MidiDevice> inputDevices,  List<MidiDevice> outputDevices,  bool canWorkOffline,  MidiDevice? selectedInputDevice,  MidiDevice? selectedOutputDevice,  int selectedSysExId,  DistingConnectionMode connectionMode,  String bridgeUrl,  String bridgeToken,  List<BridgeNtInfo> bridgeNts,  String? selectedBridgeNtName,  bool bridgeLoading,  bool bridgeConnecting,  String? bridgeError)?  selectDevice,TResult? Function( IDistingMidiManager disting,  MidiDevice? inputDevice,  MidiDevice? outputDevice,  BridgeNtInfo? bridgeNt,  String? bridgeUrl,  bool offline,  bool loading,  String? syncStatus,  double? syncProgress)?  connected,TResult? Function( IDistingMidiManager disting,  String distingVersion,  FirmwareVersion firmwareVersion,  DeviceIoProfile deviceIoProfile,  String presetName,  List<AlgorithmInfo> algorithms,  List<Slot> slots,  List<String> unitStrings,  MidiDevice? inputDevice,  MidiDevice? outputDevice,  BridgeNtInfo? bridgeNt,  String? bridgeUrl,  bool loading,  bool offline,  Uint8List? screenshot,  bool demo,  VideoStreamState? videoStream,  FirmwareRelease? availableFirmwareUpdate,  List<PerformancePageItem> perfPageItems,  bool isDirty,  String? renameConfirmationName,  bool algorithmLibraryLoading,  String? algorithmLibraryError)?  synchronized,}) {final _that = this;
switch (_that) {
case DistingStateInitial() when initial != null:
return initial();case DistingStateSelectDevice() when selectDevice != null:
return selectDevice(_that.inputDevices,_that.outputDevices,_that.canWorkOffline,_that.selectedInputDevice,_that.selectedOutputDevice,_that.selectedSysExId,_that.connectionMode,_that.bridgeUrl,_that.bridgeToken,_that.bridgeNts,_that.selectedBridgeNtName,_that.bridgeLoading,_that.bridgeConnecting,_that.bridgeError);case DistingStateConnected() when connected != null:
return connected(_that.disting,_that.inputDevice,_that.outputDevice,_that.bridgeNt,_that.bridgeUrl,_that.offline,_that.loading,_that.syncStatus,_that.syncProgress);case DistingStateSynchronized() when synchronized != null:
return synchronized(_that.disting,_that.distingVersion,_that.firmwareVersion,_that.deviceIoProfile,_that.presetName,_that.algorithms,_that.slots,_that.unitStrings,_that.inputDevice,_that.outputDevice,_that.bridgeNt,_that.bridgeUrl,_that.loading,_that.offline,_that.screenshot,_that.demo,_that.videoStream,_that.availableFirmwareUpdate,_that.perfPageItems,_that.isDirty,_that.renameConfirmationName,_that.algorithmLibraryLoading,_that.algorithmLibraryError);case _:
  return null;

}
}

}

/// @nodoc


class DistingStateInitial with DiagnosticableTreeMixin implements DistingState {
  const DistingStateInitial();
  





@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'DistingState.initial'))
    ;
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is DistingStateInitial);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'DistingState.initial()';
}


}




/// @nodoc


class DistingStateSelectDevice with DiagnosticableTreeMixin implements DistingState {
  const DistingStateSelectDevice({required  List<MidiDevice> inputDevices, required  List<MidiDevice> outputDevices, required this.canWorkOffline, this.selectedInputDevice = null, this.selectedOutputDevice = null, this.selectedSysExId = 0, this.connectionMode = DistingConnectionMode.midi, this.bridgeUrl = SettingsService.defaultBridgeUrl, this.bridgeToken = '',  List<BridgeNtInfo> bridgeNts = const [], this.selectedBridgeNtName = null, this.bridgeLoading = false, this.bridgeConnecting = false, this.bridgeError = null}): _inputDevices = inputDevices,_outputDevices = outputDevices,_bridgeNts = bridgeNts;
  

 final  List<MidiDevice> _inputDevices;
 List<MidiDevice> get inputDevices {
  if (_inputDevices is EqualUnmodifiableListView) return _inputDevices;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_inputDevices);
}

 final  List<MidiDevice> _outputDevices;
 List<MidiDevice> get outputDevices {
  if (_outputDevices is EqualUnmodifiableListView) return _outputDevices;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_outputDevices);
}

 final  bool canWorkOffline;
@JsonKey() final  MidiDevice? selectedInputDevice;
@JsonKey() final  MidiDevice? selectedOutputDevice;
@JsonKey() final  int selectedSysExId;
@JsonKey() final  DistingConnectionMode connectionMode;
@JsonKey() final  String bridgeUrl;
@JsonKey() final  String bridgeToken;
 final  List<BridgeNtInfo> _bridgeNts;
@JsonKey() List<BridgeNtInfo> get bridgeNts {
  if (_bridgeNts is EqualUnmodifiableListView) return _bridgeNts;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_bridgeNts);
}

@JsonKey() final  String? selectedBridgeNtName;
@JsonKey() final  bool bridgeLoading;
@JsonKey() final  bool bridgeConnecting;
@JsonKey() final  String? bridgeError;

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$DistingStateSelectDeviceCopyWith<DistingStateSelectDevice> get copyWith => _$DistingStateSelectDeviceCopyWithImpl<DistingStateSelectDevice>(this, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'DistingState.selectDevice'))
    ..add(DiagnosticsProperty('inputDevices', inputDevices))..add(DiagnosticsProperty('outputDevices', outputDevices))..add(DiagnosticsProperty('canWorkOffline', canWorkOffline))..add(DiagnosticsProperty('selectedInputDevice', selectedInputDevice))..add(DiagnosticsProperty('selectedOutputDevice', selectedOutputDevice))..add(DiagnosticsProperty('selectedSysExId', selectedSysExId))..add(DiagnosticsProperty('connectionMode', connectionMode))..add(DiagnosticsProperty('bridgeUrl', bridgeUrl))..add(DiagnosticsProperty('bridgeToken', bridgeToken))..add(DiagnosticsProperty('bridgeNts', bridgeNts))..add(DiagnosticsProperty('selectedBridgeNtName', selectedBridgeNtName))..add(DiagnosticsProperty('bridgeLoading', bridgeLoading))..add(DiagnosticsProperty('bridgeConnecting', bridgeConnecting))..add(DiagnosticsProperty('bridgeError', bridgeError));
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is DistingStateSelectDevice&&const DeepCollectionEquality().equals(other.inputDevices, _inputDevices)&&const DeepCollectionEquality().equals(other.outputDevices, _outputDevices)&&(identical(other.canWorkOffline, canWorkOffline) || other.canWorkOffline == canWorkOffline)&&(identical(other.selectedInputDevice, selectedInputDevice) || other.selectedInputDevice == selectedInputDevice)&&(identical(other.selectedOutputDevice, selectedOutputDevice) || other.selectedOutputDevice == selectedOutputDevice)&&(identical(other.selectedSysExId, selectedSysExId) || other.selectedSysExId == selectedSysExId)&&(identical(other.connectionMode, connectionMode) || other.connectionMode == connectionMode)&&(identical(other.bridgeUrl, bridgeUrl) || other.bridgeUrl == bridgeUrl)&&(identical(other.bridgeToken, bridgeToken) || other.bridgeToken == bridgeToken)&&const DeepCollectionEquality().equals(other.bridgeNts, _bridgeNts)&&(identical(other.selectedBridgeNtName, selectedBridgeNtName) || other.selectedBridgeNtName == selectedBridgeNtName)&&(identical(other.bridgeLoading, bridgeLoading) || other.bridgeLoading == bridgeLoading)&&(identical(other.bridgeConnecting, bridgeConnecting) || other.bridgeConnecting == bridgeConnecting)&&(identical(other.bridgeError, bridgeError) || other.bridgeError == bridgeError));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_inputDevices),const DeepCollectionEquality().hash(_outputDevices),canWorkOffline,selectedInputDevice,selectedOutputDevice,selectedSysExId,connectionMode,bridgeUrl,bridgeToken,const DeepCollectionEquality().hash(_bridgeNts),selectedBridgeNtName,bridgeLoading,bridgeConnecting,bridgeError);
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'DistingState.selectDevice(inputDevices: $inputDevices, outputDevices: $outputDevices, canWorkOffline: $canWorkOffline, selectedInputDevice: $selectedInputDevice, selectedOutputDevice: $selectedOutputDevice, selectedSysExId: $selectedSysExId, connectionMode: $connectionMode, bridgeUrl: $bridgeUrl, bridgeToken: $bridgeToken, bridgeNts: $bridgeNts, selectedBridgeNtName: $selectedBridgeNtName, bridgeLoading: $bridgeLoading, bridgeConnecting: $bridgeConnecting, bridgeError: $bridgeError)';
}


}

/// @nodoc
abstract mixin class $DistingStateSelectDeviceCopyWith<$Res> implements $DistingStateCopyWith<$Res> {
  factory $DistingStateSelectDeviceCopyWith(DistingStateSelectDevice value, $Res Function(DistingStateSelectDevice) _then) = _$DistingStateSelectDeviceCopyWithImpl;
@useResult
$Res call({
 List<MidiDevice> inputDevices, List<MidiDevice> outputDevices, bool canWorkOffline, MidiDevice? selectedInputDevice, MidiDevice? selectedOutputDevice, int selectedSysExId, DistingConnectionMode connectionMode, String bridgeUrl, String bridgeToken, List<BridgeNtInfo> bridgeNts, String? selectedBridgeNtName, bool bridgeLoading, bool bridgeConnecting, String? bridgeError
});




}
/// @nodoc
class _$DistingStateSelectDeviceCopyWithImpl<$Res>
    implements $DistingStateSelectDeviceCopyWith<$Res> {
  _$DistingStateSelectDeviceCopyWithImpl(this._self, this._then);

  final DistingStateSelectDevice _self;
  final $Res Function(DistingStateSelectDevice) _then;

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? inputDevices = null,Object? outputDevices = null,Object? canWorkOffline = null,Object? selectedInputDevice = freezed,Object? selectedOutputDevice = freezed,Object? selectedSysExId = null,Object? connectionMode = null,Object? bridgeUrl = null,Object? bridgeToken = null,Object? bridgeNts = null,Object? selectedBridgeNtName = freezed,Object? bridgeLoading = null,Object? bridgeConnecting = null,Object? bridgeError = freezed,}) {
  return _then(DistingStateSelectDevice(
inputDevices: null == inputDevices ? _self._inputDevices : inputDevices // ignore: cast_nullable_to_non_nullable
as List<MidiDevice>,outputDevices: null == outputDevices ? _self._outputDevices : outputDevices // ignore: cast_nullable_to_non_nullable
as List<MidiDevice>,canWorkOffline: null == canWorkOffline ? _self.canWorkOffline : canWorkOffline // ignore: cast_nullable_to_non_nullable
as bool,selectedInputDevice: freezed == selectedInputDevice ? _self.selectedInputDevice : selectedInputDevice // ignore: cast_nullable_to_non_nullable
as MidiDevice?,selectedOutputDevice: freezed == selectedOutputDevice ? _self.selectedOutputDevice : selectedOutputDevice // ignore: cast_nullable_to_non_nullable
as MidiDevice?,selectedSysExId: null == selectedSysExId ? _self.selectedSysExId : selectedSysExId // ignore: cast_nullable_to_non_nullable
as int,connectionMode: null == connectionMode ? _self.connectionMode : connectionMode // ignore: cast_nullable_to_non_nullable
as DistingConnectionMode,bridgeUrl: null == bridgeUrl ? _self.bridgeUrl : bridgeUrl // ignore: cast_nullable_to_non_nullable
as String,bridgeToken: null == bridgeToken ? _self.bridgeToken : bridgeToken // ignore: cast_nullable_to_non_nullable
as String,bridgeNts: null == bridgeNts ? _self._bridgeNts : bridgeNts // ignore: cast_nullable_to_non_nullable
as List<BridgeNtInfo>,selectedBridgeNtName: freezed == selectedBridgeNtName ? _self.selectedBridgeNtName : selectedBridgeNtName // ignore: cast_nullable_to_non_nullable
as String?,bridgeLoading: null == bridgeLoading ? _self.bridgeLoading : bridgeLoading // ignore: cast_nullable_to_non_nullable
as bool,bridgeConnecting: null == bridgeConnecting ? _self.bridgeConnecting : bridgeConnecting // ignore: cast_nullable_to_non_nullable
as bool,bridgeError: freezed == bridgeError ? _self.bridgeError : bridgeError // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class DistingStateConnected with DiagnosticableTreeMixin implements DistingState {
  const DistingStateConnected({required this.disting, this.inputDevice, this.outputDevice, this.bridgeNt = null, this.bridgeUrl = null, this.offline = false, this.loading = false, this.syncStatus = null, this.syncProgress = null});
  

 final  IDistingMidiManager disting;
 final  MidiDevice? inputDevice;
 final  MidiDevice? outputDevice;
@JsonKey() final  BridgeNtInfo? bridgeNt;
@JsonKey() final  String? bridgeUrl;
@JsonKey() final  bool offline;
@JsonKey() final  bool loading;
@JsonKey() final  String? syncStatus;
@JsonKey() final  double? syncProgress;

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$DistingStateConnectedCopyWith<DistingStateConnected> get copyWith => _$DistingStateConnectedCopyWithImpl<DistingStateConnected>(this, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'DistingState.connected'))
    ..add(DiagnosticsProperty('disting', disting))..add(DiagnosticsProperty('inputDevice', inputDevice))..add(DiagnosticsProperty('outputDevice', outputDevice))..add(DiagnosticsProperty('bridgeNt', bridgeNt))..add(DiagnosticsProperty('bridgeUrl', bridgeUrl))..add(DiagnosticsProperty('offline', offline))..add(DiagnosticsProperty('loading', loading))..add(DiagnosticsProperty('syncStatus', syncStatus))..add(DiagnosticsProperty('syncProgress', syncProgress));
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is DistingStateConnected&&(identical(other.disting, disting) || other.disting == disting)&&(identical(other.inputDevice, inputDevice) || other.inputDevice == inputDevice)&&(identical(other.outputDevice, outputDevice) || other.outputDevice == outputDevice)&&(identical(other.bridgeNt, bridgeNt) || other.bridgeNt == bridgeNt)&&(identical(other.bridgeUrl, bridgeUrl) || other.bridgeUrl == bridgeUrl)&&(identical(other.offline, offline) || other.offline == offline)&&(identical(other.loading, loading) || other.loading == loading)&&(identical(other.syncStatus, syncStatus) || other.syncStatus == syncStatus)&&(identical(other.syncProgress, syncProgress) || other.syncProgress == syncProgress));
}


@override
int get hashCode {
    return Object.hash(runtimeType,disting,inputDevice,outputDevice,bridgeNt,bridgeUrl,offline,loading,syncStatus,syncProgress);
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'DistingState.connected(disting: $disting, inputDevice: $inputDevice, outputDevice: $outputDevice, bridgeNt: $bridgeNt, bridgeUrl: $bridgeUrl, offline: $offline, loading: $loading, syncStatus: $syncStatus, syncProgress: $syncProgress)';
}


}

/// @nodoc
abstract mixin class $DistingStateConnectedCopyWith<$Res> implements $DistingStateCopyWith<$Res> {
  factory $DistingStateConnectedCopyWith(DistingStateConnected value, $Res Function(DistingStateConnected) _then) = _$DistingStateConnectedCopyWithImpl;
@useResult
$Res call({
 IDistingMidiManager disting, MidiDevice? inputDevice, MidiDevice? outputDevice, BridgeNtInfo? bridgeNt, String? bridgeUrl, bool offline, bool loading, String? syncStatus, double? syncProgress
});




}
/// @nodoc
class _$DistingStateConnectedCopyWithImpl<$Res>
    implements $DistingStateConnectedCopyWith<$Res> {
  _$DistingStateConnectedCopyWithImpl(this._self, this._then);

  final DistingStateConnected _self;
  final $Res Function(DistingStateConnected) _then;

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? disting = null,Object? inputDevice = freezed,Object? outputDevice = freezed,Object? bridgeNt = freezed,Object? bridgeUrl = freezed,Object? offline = null,Object? loading = null,Object? syncStatus = freezed,Object? syncProgress = freezed,}) {
  return _then(DistingStateConnected(
disting: null == disting ? _self.disting : disting // ignore: cast_nullable_to_non_nullable
as IDistingMidiManager,inputDevice: freezed == inputDevice ? _self.inputDevice : inputDevice // ignore: cast_nullable_to_non_nullable
as MidiDevice?,outputDevice: freezed == outputDevice ? _self.outputDevice : outputDevice // ignore: cast_nullable_to_non_nullable
as MidiDevice?,bridgeNt: freezed == bridgeNt ? _self.bridgeNt : bridgeNt // ignore: cast_nullable_to_non_nullable
as BridgeNtInfo?,bridgeUrl: freezed == bridgeUrl ? _self.bridgeUrl : bridgeUrl // ignore: cast_nullable_to_non_nullable
as String?,offline: null == offline ? _self.offline : offline // ignore: cast_nullable_to_non_nullable
as bool,loading: null == loading ? _self.loading : loading // ignore: cast_nullable_to_non_nullable
as bool,syncStatus: freezed == syncStatus ? _self.syncStatus : syncStatus // ignore: cast_nullable_to_non_nullable
as String?,syncProgress: freezed == syncProgress ? _self.syncProgress : syncProgress // ignore: cast_nullable_to_non_nullable
as double?,
  ));
}


}

/// @nodoc


class DistingStateSynchronized with DiagnosticableTreeMixin implements DistingState {
  const DistingStateSynchronized({required this.disting, required this.distingVersion, required this.firmwareVersion, this.deviceIoProfile = DeviceIoProfile.distingExtended, required this.presetName, required  List<AlgorithmInfo> algorithms, required  List<Slot> slots, required  List<String> unitStrings, this.inputDevice = null, this.outputDevice = null, this.bridgeNt = null, this.bridgeUrl = null, this.loading = false, this.offline = false, this.screenshot = null, this.demo = false, this.videoStream = null, this.availableFirmwareUpdate = null,  List<PerformancePageItem> perfPageItems = const [], this.isDirty = false, this.renameConfirmationName = null, this.algorithmLibraryLoading = false, this.algorithmLibraryError = null}): _algorithms = algorithms,_slots = slots,_unitStrings = unitStrings,_perfPageItems = perfPageItems;
  

 final  IDistingMidiManager disting;
 final  String distingVersion;
 final  FirmwareVersion firmwareVersion;
@JsonKey() final  DeviceIoProfile deviceIoProfile;
 final  String presetName;
 final  List<AlgorithmInfo> _algorithms;
 List<AlgorithmInfo> get algorithms {
  if (_algorithms is EqualUnmodifiableListView) return _algorithms;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_algorithms);
}

 final  List<Slot> _slots;
 List<Slot> get slots {
  if (_slots is EqualUnmodifiableListView) return _slots;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_slots);
}

 final  List<String> _unitStrings;
 List<String> get unitStrings {
  if (_unitStrings is EqualUnmodifiableListView) return _unitStrings;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_unitStrings);
}

@JsonKey() final  MidiDevice? inputDevice;
@JsonKey() final  MidiDevice? outputDevice;
@JsonKey() final  BridgeNtInfo? bridgeNt;
@JsonKey() final  String? bridgeUrl;
@JsonKey() final  bool loading;
@JsonKey() final  bool offline;
@JsonKey() final  Uint8List? screenshot;
@JsonKey() final  bool demo;
@JsonKey() final  VideoStreamState? videoStream;
/// Available firmware update (null if no update available or not checked)
@JsonKey() final  FirmwareRelease? availableFirmwareUpdate;
/// Performance page items (firmware v1.16+, populated via SysEx 0x57/0x58)
 final  List<PerformancePageItem> _perfPageItems;
/// Performance page items (firmware v1.16+, populated via SysEx 0x57/0x58)
@JsonKey() List<PerformancePageItem> get perfPageItems {
  if (_perfPageItems is EqualUnmodifiableListView) return _perfPageItems;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_perfPageItems);
}

/// True when the in-memory preset has been mutated since the last
/// save / load / new / device refresh. Cleared on save/load/new/refresh.
@JsonKey() final  bool isDirty;
/// The name of a preset that is currently awaiting confirmation to be overwritten
@JsonKey() final  String? renameConfirmationName;
@JsonKey() final  bool algorithmLibraryLoading;
@JsonKey() final  String? algorithmLibraryError;

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$DistingStateSynchronizedCopyWith<DistingStateSynchronized> get copyWith => _$DistingStateSynchronizedCopyWithImpl<DistingStateSynchronized>(this, _$identity);


@override
void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
    ..add(DiagnosticsProperty('type', 'DistingState.synchronized'))
    ..add(DiagnosticsProperty('disting', disting))..add(DiagnosticsProperty('distingVersion', distingVersion))..add(DiagnosticsProperty('firmwareVersion', firmwareVersion))..add(DiagnosticsProperty('deviceIoProfile', deviceIoProfile))..add(DiagnosticsProperty('presetName', presetName))..add(DiagnosticsProperty('algorithms', algorithms))..add(DiagnosticsProperty('slots', slots))..add(DiagnosticsProperty('unitStrings', unitStrings))..add(DiagnosticsProperty('inputDevice', inputDevice))..add(DiagnosticsProperty('outputDevice', outputDevice))..add(DiagnosticsProperty('bridgeNt', bridgeNt))..add(DiagnosticsProperty('bridgeUrl', bridgeUrl))..add(DiagnosticsProperty('loading', loading))..add(DiagnosticsProperty('offline', offline))..add(DiagnosticsProperty('screenshot', screenshot))..add(DiagnosticsProperty('demo', demo))..add(DiagnosticsProperty('videoStream', videoStream))..add(DiagnosticsProperty('availableFirmwareUpdate', availableFirmwareUpdate))..add(DiagnosticsProperty('perfPageItems', perfPageItems))..add(DiagnosticsProperty('isDirty', isDirty))..add(DiagnosticsProperty('renameConfirmationName', renameConfirmationName))..add(DiagnosticsProperty('algorithmLibraryLoading', algorithmLibraryLoading))..add(DiagnosticsProperty('algorithmLibraryError', algorithmLibraryError));
}

@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is DistingStateSynchronized&&(identical(other.disting, disting) || other.disting == disting)&&(identical(other.distingVersion, distingVersion) || other.distingVersion == distingVersion)&&(identical(other.firmwareVersion, firmwareVersion) || other.firmwareVersion == firmwareVersion)&&(identical(other.deviceIoProfile, deviceIoProfile) || other.deviceIoProfile == deviceIoProfile)&&(identical(other.presetName, presetName) || other.presetName == presetName)&&const DeepCollectionEquality().equals(other.algorithms, _algorithms)&&const DeepCollectionEquality().equals(other.slots, _slots)&&const DeepCollectionEquality().equals(other.unitStrings, _unitStrings)&&(identical(other.inputDevice, inputDevice) || other.inputDevice == inputDevice)&&(identical(other.outputDevice, outputDevice) || other.outputDevice == outputDevice)&&(identical(other.bridgeNt, bridgeNt) || other.bridgeNt == bridgeNt)&&(identical(other.bridgeUrl, bridgeUrl) || other.bridgeUrl == bridgeUrl)&&(identical(other.loading, loading) || other.loading == loading)&&(identical(other.offline, offline) || other.offline == offline)&&const DeepCollectionEquality().equals(other.screenshot, screenshot)&&(identical(other.demo, demo) || other.demo == demo)&&(identical(other.videoStream, videoStream) || other.videoStream == videoStream)&&(identical(other.availableFirmwareUpdate, availableFirmwareUpdate) || other.availableFirmwareUpdate == availableFirmwareUpdate)&&const DeepCollectionEquality().equals(other.perfPageItems, _perfPageItems)&&(identical(other.isDirty, isDirty) || other.isDirty == isDirty)&&(identical(other.renameConfirmationName, renameConfirmationName) || other.renameConfirmationName == renameConfirmationName)&&(identical(other.algorithmLibraryLoading, algorithmLibraryLoading) || other.algorithmLibraryLoading == algorithmLibraryLoading)&&(identical(other.algorithmLibraryError, algorithmLibraryError) || other.algorithmLibraryError == algorithmLibraryError));
}


@override
int get hashCode {
    return Object.hashAll([runtimeType,disting,distingVersion,firmwareVersion,deviceIoProfile,presetName,const DeepCollectionEquality().hash(_algorithms),const DeepCollectionEquality().hash(_slots),const DeepCollectionEquality().hash(_unitStrings),inputDevice,outputDevice,bridgeNt,bridgeUrl,loading,offline,const DeepCollectionEquality().hash(screenshot),demo,videoStream,availableFirmwareUpdate,const DeepCollectionEquality().hash(_perfPageItems),isDirty,renameConfirmationName,algorithmLibraryLoading,algorithmLibraryError]);
}

@override
String toString({ DiagnosticLevel minLevel = DiagnosticLevel.info }) {
    return 'DistingState.synchronized(disting: $disting, distingVersion: $distingVersion, firmwareVersion: $firmwareVersion, deviceIoProfile: $deviceIoProfile, presetName: $presetName, algorithms: $algorithms, slots: $slots, unitStrings: $unitStrings, inputDevice: $inputDevice, outputDevice: $outputDevice, bridgeNt: $bridgeNt, bridgeUrl: $bridgeUrl, loading: $loading, offline: $offline, screenshot: $screenshot, demo: $demo, videoStream: $videoStream, availableFirmwareUpdate: $availableFirmwareUpdate, perfPageItems: $perfPageItems, isDirty: $isDirty, renameConfirmationName: $renameConfirmationName, algorithmLibraryLoading: $algorithmLibraryLoading, algorithmLibraryError: $algorithmLibraryError)';
}


}

/// @nodoc
abstract mixin class $DistingStateSynchronizedCopyWith<$Res> implements $DistingStateCopyWith<$Res> {
  factory $DistingStateSynchronizedCopyWith(DistingStateSynchronized value, $Res Function(DistingStateSynchronized) _then) = _$DistingStateSynchronizedCopyWithImpl;
@useResult
$Res call({
 IDistingMidiManager disting, String distingVersion, FirmwareVersion firmwareVersion, DeviceIoProfile deviceIoProfile, String presetName, List<AlgorithmInfo> algorithms, List<Slot> slots, List<String> unitStrings, MidiDevice? inputDevice, MidiDevice? outputDevice, BridgeNtInfo? bridgeNt, String? bridgeUrl, bool loading, bool offline, Uint8List? screenshot, bool demo, VideoStreamState? videoStream, FirmwareRelease? availableFirmwareUpdate, List<PerformancePageItem> perfPageItems, bool isDirty, String? renameConfirmationName, bool algorithmLibraryLoading, String? algorithmLibraryError
});


$VideoStreamStateCopyWith<$Res>? get videoStream;$FirmwareReleaseCopyWith<$Res>? get availableFirmwareUpdate;

}
/// @nodoc
class _$DistingStateSynchronizedCopyWithImpl<$Res>
    implements $DistingStateSynchronizedCopyWith<$Res> {
  _$DistingStateSynchronizedCopyWithImpl(this._self, this._then);

  final DistingStateSynchronized _self;
  final $Res Function(DistingStateSynchronized) _then;

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? disting = null,Object? distingVersion = null,Object? firmwareVersion = null,Object? deviceIoProfile = null,Object? presetName = null,Object? algorithms = null,Object? slots = null,Object? unitStrings = null,Object? inputDevice = freezed,Object? outputDevice = freezed,Object? bridgeNt = freezed,Object? bridgeUrl = freezed,Object? loading = null,Object? offline = null,Object? screenshot = freezed,Object? demo = null,Object? videoStream = freezed,Object? availableFirmwareUpdate = freezed,Object? perfPageItems = null,Object? isDirty = null,Object? renameConfirmationName = freezed,Object? algorithmLibraryLoading = null,Object? algorithmLibraryError = freezed,}) {
  return _then(DistingStateSynchronized(
disting: null == disting ? _self.disting : disting // ignore: cast_nullable_to_non_nullable
as IDistingMidiManager,distingVersion: null == distingVersion ? _self.distingVersion : distingVersion // ignore: cast_nullable_to_non_nullable
as String,firmwareVersion: null == firmwareVersion ? _self.firmwareVersion : firmwareVersion // ignore: cast_nullable_to_non_nullable
as FirmwareVersion,deviceIoProfile: null == deviceIoProfile ? _self.deviceIoProfile : deviceIoProfile // ignore: cast_nullable_to_non_nullable
as DeviceIoProfile,presetName: null == presetName ? _self.presetName : presetName // ignore: cast_nullable_to_non_nullable
as String,algorithms: null == algorithms ? _self._algorithms : algorithms // ignore: cast_nullable_to_non_nullable
as List<AlgorithmInfo>,slots: null == slots ? _self._slots : slots // ignore: cast_nullable_to_non_nullable
as List<Slot>,unitStrings: null == unitStrings ? _self._unitStrings : unitStrings // ignore: cast_nullable_to_non_nullable
as List<String>,inputDevice: freezed == inputDevice ? _self.inputDevice : inputDevice // ignore: cast_nullable_to_non_nullable
as MidiDevice?,outputDevice: freezed == outputDevice ? _self.outputDevice : outputDevice // ignore: cast_nullable_to_non_nullable
as MidiDevice?,bridgeNt: freezed == bridgeNt ? _self.bridgeNt : bridgeNt // ignore: cast_nullable_to_non_nullable
as BridgeNtInfo?,bridgeUrl: freezed == bridgeUrl ? _self.bridgeUrl : bridgeUrl // ignore: cast_nullable_to_non_nullable
as String?,loading: null == loading ? _self.loading : loading // ignore: cast_nullable_to_non_nullable
as bool,offline: null == offline ? _self.offline : offline // ignore: cast_nullable_to_non_nullable
as bool,screenshot: freezed == screenshot ? _self.screenshot : screenshot // ignore: cast_nullable_to_non_nullable
as Uint8List?,demo: null == demo ? _self.demo : demo // ignore: cast_nullable_to_non_nullable
as bool,videoStream: freezed == videoStream ? _self.videoStream : videoStream // ignore: cast_nullable_to_non_nullable
as VideoStreamState?,availableFirmwareUpdate: freezed == availableFirmwareUpdate ? _self.availableFirmwareUpdate : availableFirmwareUpdate // ignore: cast_nullable_to_non_nullable
as FirmwareRelease?,perfPageItems: null == perfPageItems ? _self._perfPageItems : perfPageItems // ignore: cast_nullable_to_non_nullable
as List<PerformancePageItem>,isDirty: null == isDirty ? _self.isDirty : isDirty // ignore: cast_nullable_to_non_nullable
as bool,renameConfirmationName: freezed == renameConfirmationName ? _self.renameConfirmationName : renameConfirmationName // ignore: cast_nullable_to_non_nullable
as String?,algorithmLibraryLoading: null == algorithmLibraryLoading ? _self.algorithmLibraryLoading : algorithmLibraryLoading // ignore: cast_nullable_to_non_nullable
as bool,algorithmLibraryError: freezed == algorithmLibraryError ? _self.algorithmLibraryError : algorithmLibraryError // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$VideoStreamStateCopyWith<$Res>? get videoStream {
    if (_self.videoStream == null) {
    return null;
  }

  return $VideoStreamStateCopyWith<$Res>(_self.videoStream!, (value) {
    return _then(_self.copyWith(videoStream: value));
  });
}/// Create a copy of DistingState
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$FirmwareReleaseCopyWith<$Res>? get availableFirmwareUpdate {
    if (_self.availableFirmwareUpdate == null) {
    return null;
  }

  return $FirmwareReleaseCopyWith<$Res>(_self.availableFirmwareUpdate!, (value) {
    return _then(_self.copyWith(availableFirmwareUpdate: value));
  });
}
}

// dart format on
