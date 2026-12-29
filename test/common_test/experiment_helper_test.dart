import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Evaluator/experiment_helper.dart';

/// `ExperimentHelper` is what keeps an exposure from being reported twice.
///
/// Tested directly rather than through the SDK: once an instance is disposed
/// it reports nothing to the outside, so there is no black-box way to observe
/// that its history was reset.
void main() {
  group('ExperimentHelper', () {
    GBExperiment experiment(String key) =>
        GBExperiment(key: key, variations: const [0, 1]);

    GBExperimentResult result({
      String hashAttribute = 'id',
      String hashValue = 'user-1',
      int variationID = 0,
    }) =>
        GBExperimentResult(
          inExperiment: true,
          key: '$variationID',
          hashAttribute: hashAttribute,
          hashValue: hashValue,
          variationID: variationID,
        );

    test('reports an exposure once', () {
      final helper = ExperimentHelper();
      final exp = experiment('exp-a');

      expect(helper.isTracked(exp, result()), isFalse,
          reason: 'first time: nobody has reported it yet');
      expect(helper.isTracked(exp, result()), isTrue);
    });

    test('a different variation is a different exposure', () {
      final helper = ExperimentHelper();
      final exp = experiment('exp-a');
      helper.isTracked(exp, result(variationID: 0));

      expect(helper.isTracked(exp, result(variationID: 1)), isFalse);
    });

    test('a different user is a different exposure', () {
      // The key carries hashAttribute and hashValue, which is why the history
      // survives a user switch instead of being reset on one.
      final helper = ExperimentHelper();
      final exp = experiment('exp-a');
      helper.isTracked(exp, result(hashValue: 'user-1'));

      expect(helper.isTracked(exp, result(hashValue: 'user-2')), isFalse);
      expect(helper.isTracked(exp, result(hashValue: 'user-1')), isTrue,
          reason: 'the first user is still remembered');
    });

    test('two helpers do not share a history', () {
      // Each SDK instance owns one. A shared set let an instance with no sink
      // at all mark an exposure as reported and silence every other instance.
      final first = ExperimentHelper();
      final second = ExperimentHelper();
      final exp = experiment('exp-a');

      first.isTracked(exp, result());

      expect(second.isTracked(exp, result()), isFalse);
    });

    test('clear forgets everything reported so far', () {
      final helper = ExperimentHelper();
      final exp = experiment('exp-a');
      helper.isTracked(exp, result());
      expect(helper.isTracked(exp, result()), isTrue);

      helper.clear();

      expect(helper.isTracked(exp, result()), isFalse);
    });

    test('clear is safe on an empty history', () {
      expect(ExperimentHelper().clear, returnsNormally);
    });
  });
}
