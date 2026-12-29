## [4.3.0](https://github.com/growthbook/growthbook-flutter/compare/v4.2.5...v4.3.0) (2026-07-15)


### Features

* add case-insensitive condition operators ([#163](https://github.com/growthbook/growthbook-flutter/issues/163)) ([01ed23d](https://github.com/growthbook/growthbook-flutter/commit/01ed23d))
* add configurable logger with log level support ([#161](https://github.com/growthbook/growthbook-flutter/issues/161)) ([ee0d723](https://github.com/growthbook/growthbook-flutter/commit/ee0d723))


### Bug Fixes

* **ci:** enforce dart format with --set-exit-if-changed ([#162](https://github.com/growthbook/growthbook-flutter/issues/162)) ([d51dfbd](https://github.com/growthbook/growthbook-flutter/commit/d51dfbd))

## [5.1.2](https://github.com/growthbook/growthbook-flutter/compare/v5.1.1...v5.1.2) (2026-12-29)


### Bug Fixes

* back off after short-lived SSE streams ([#221](https://github.com/growthbook/growthbook-flutter/issues/221)) ([89b2cf1](https://github.com/growthbook/growthbook-flutter/commit/89b2cf17854201f00f1e7d1b0aec0e9024f1a857))
* load cached saved groups on startup ([#222](https://github.com/growthbook/growthbook-flutter/issues/222)) ([06f55ee](https://github.com/growthbook/growthbook-flutter/commit/06f55ee54445fdab3a470fd32b1c1fc1508864fd))
* stop reporting and forget exposure history after dispose() ([#211](https://github.com/growthbook/growthbook-flutter/issues/211)) ([3a257f5](https://github.com/growthbook/growthbook-flutter/commit/3a257f597f0548a320cc1a1a7ac6c6e952487b2f))
* **tracking:** default ingestor host to us-east-1.gb-ingest.com ([#209](https://github.com/growthbook/growthbook-flutter/issues/209)) ([d581fe7](https://github.com/growthbook/growthbook-flutter/commit/d581fe78a7e083786df6c47daf8b111b5bc74244))

## [5.1.1](https://github.com/growthbook/growthbook-flutter/compare/v5.1.0...v5.1.1) (2026-11-26)


### Bug Fixes

* prevent Android ANRs caused by blocking feature cache writes on the main thread ([#207](https://github.com/growthbook/growthbook-flutter/issues/207)) ([8127b88](https://github.com/growthbook/growthbook-flutter/commit/8127b886be1f0204bbf35909cd0a99d4805a8872))

## [5.1.0](https://github.com/growthbook/growthbook-flutter/compare/v5.0.1...v5.1.0) (2026-11-19)


### Features

* add remote saved groups (savedGroupReferencesRemote) ([#197](https://github.com/growthbook/growthbook-flutter/issues/197)) ([da9eb5b](https://github.com/growthbook/growthbook-flutter/commit/da9eb5ba7140c2325e50709c7f69ff78c342e3b4))
* support saved group references v2 ($savedGroup) ([#195](https://github.com/growthbook/growthbook-flutter/issues/195)) ([ef728f9](https://github.com/growthbook/growthbook-flutter/commit/ef728f9d05f4f110fabab04796e99452e04b96a8))

## [5.0.1](https://github.com/growthbook/growthbook-flutter/compare/v5.0.0...v5.0.1) (2026-11-17)


### Bug Fixes

* avoid quadratic regex when stripping version build metadata ([#203](https://github.com/growthbook/growthbook-flutter/issues/203)) ([95cf11a](https://github.com/growthbook/growthbook-flutter/commit/95cf11a6e01c8f1899f6acd5ae7be1f095c14bcf))

## [5.0.0](https://github.com/growthbook/growthbook-flutter/compare/v4.5.0...v5.0.0) (2026-10-30)


### ⚠ BREAKING CHANGES

* Targeting conditions are strict about types: values are no longer converted between types, negated operators always give the opposite result of their positive form, booleans are not ordered, and version operators need two strings or two numbers. Conditions that use an operator or saved group type the SDK does not support always fail, even under $not or $nor. Only strings and numbers can be hash attributes; other values (booleans, arrays, objects, 0 and "") count as missing. Percentage rollouts no longer include one extra hash bucket.

### Features

* align with spec 0.12.0 (strict types, condition edge cases, bucketing) ([#194](https://github.com/growthbook/growthbook-flutter/issues/194)) ([cf92901](https://github.com/growthbook/growthbook-flutter/commit/cf929011303f9dd08232171c8f139230f49fbeff))

## [4.5.0](https://github.com/growthbook/growthbook-flutter/compare/v4.4.0...v4.5.0) (2026-10-19)


### Features

* deduplicate events, add logEvent, and allow turning off feature usage events ([#181](https://github.com/growthbook/growthbook-flutter/issues/181)) ([8aa23bb](https://github.com/growthbook/growthbook-flutter/commit/8aa23bbd7b74d500831073e1fa77ce53841b2045))


### Bug Fixes

* record feature flag experiment exposures and correct the ingest payload ([#180](https://github.com/growthbook/growthbook-flutter/issues/180)) ([3198011](https://github.com/growthbook/growthbook-flutter/commit/31980119cd91c3bfcbd0325dede6cdaa7c09099c))

## [4.4.0](https://github.com/growthbook/growthbook-flutter/compare/v4.3.1...v4.4.0) (2026-08-04)


### Features

* implement tracking plugins for Flutter SDK ([#148](https://github.com/growthbook/growthbook-flutter/issues/148)) ([082d259](https://github.com/growthbook/growthbook-flutter/commit/082d2590d6e8b2536d260d7fbccc236f1cf55f63))
* pass GBError to refresh handler ([#109](https://github.com/growthbook/growthbook-flutter/issues/109)) ([9307ed4](https://github.com/growthbook/growthbook-flutter/commit/9307ed42e4214df962f52d4692ffef829d6d3e41))

## [4.3.1](https://github.com/growthbook/growthbook-flutter/compare/v4.3.0...v4.3.1) (2026-07-17)


### Bug Fixes

* correct sticky bucketing implementation ([#151](https://github.com/growthbook/growthbook-flutter/issues/151)) ([c6b37c4](https://github.com/growthbook/growthbook-flutter/commit/c6b37c47d54864c48d1861ba207ee0619ec74b78))

## [4.1.1](https://github.com/growthbook/growthbook-flutter/compare/v4.1.0...v4.1.1) (2025-11-21)


### Bug Fixes

* **feature_viewmodel:** implement single-flight for feature fetch ([5bbeb13](https://github.com/growthbook/growthbook-flutter/commit/5bbeb137cd3c8ec69b6f1b7526f1eaef769def4a))
* growthbook feth/refresh logic update ([ff76f2a](https://github.com/growthbook/growthbook-flutter/commit/ff76f2aeec4a39b02d444fde34b1eead427eb986))

## [4.2.5](https://github.com/growthbook/growthbook-flutter/compare/v4.2.4...v4.2.5) (2026-06-12)


### Bug Fixes

* fix URL construction in GBContext to handle trailing slashes ([#147](https://github.com/growthbook/growthbook-flutter/issues/147)) ([24f9d4f](https://github.com/growthbook/growthbook-flutter/commit/24f9d4fc14f07c44bb2d0bebcba568b433a95648))
* resolve dart analyzer warnings in test files ([c5b0486](https://github.com/growthbook/growthbook-flutter/commit/c5b04861385222bab52c634837677788afdf267e))

## [4.2.4](https://github.com/growthbook/growthbook-flutter/compare/v4.2.3...v4.2.4) (2026-03-05)


### Bug Fixes

* guard _fetchCachedFeatures against empty/corrupt cache data ([#145](https://github.com/growthbook/growthbook-flutter/issues/145)) ([8adb57e](https://github.com/growthbook/growthbook-flutter/commit/8adb57e0fbd050231b169545173eaeb2f5ab8ceb))

## [4.2.3](https://github.com/growthbook/growthbook-flutter/compare/v4.2.2...v4.2.3) (2026-03-03)


### Bug Fixes

* Handle HTTP 304 (Not Modified) as success instead of error      ([#143](https://github.com/growthbook/growthbook-flutter/issues/143)) ([585beb7](https://github.com/growthbook/growthbook-flutter/commit/585beb7c2babc95ed70c0fbcf1640fc301b6017d))
* use Uri class for URL construction in GBContext ([#139](https://github.com/growthbook/growthbook-flutter/issues/139)) ([c736f7c](https://github.com/growthbook/growthbook-flutter/commit/c736f7c3ae4482b317f43bb92ed77d206bca0fa0))

## [4.2.2](https://github.com/growthbook/growthbook-flutter/compare/v4.2.1...v4.2.2) (2026-01-22)


### Bug Fixes

* **encryption:** handle encrypted features in network fetch ([8555361](https://github.com/growthbook/growthbook-flutter/commit/855536142aacee39de2bf61f525464aac99489e6))

## [4.2.1](https://github.com/growthbook/growthbook-flutter/compare/v4.2.0...v4.2.1) (2026-01-20)


### Bug Fixes

* Fixed Bucketing Regression
* Fix FNV1a to accept full 16-bit values for cross-platform consistency preventing users from falling into different buckets on different devices.
* Updated test scenario spec - Merge pull request [#134](https://github.com/growthbook/growthbook-flutter/issues/134) from growthbook/fix/forced-v1-check ([dc7bf03](https://github.com/growthbook/growthbook-flutter/commit/dc7bf03a27e665fd74af9cb1a7d9557906bee479))

## [4.2.0](https://github.com/growthbook/growthbook-flutter/compare/v4.1.1...v4.2.0) (2026-01-06)


### Features

* Implement ETag caching ([#132](https://github.com/growthbook/growthbook-flutter/issues/132)) ([0c86fb5](https://github.com/growthbook/growthbook-flutter/commit/0c86fb5ed93d14a638ae5c997c931e3dcdae5881))

## [4.1.0](https://github.com/growthbook/growthbook-flutter/compare/v4.0.0...v4.1.0) (2025-10-02)


### Features

* adjust dependencies for alpha release compatible with Flutter 3… ([1b084c9](https://github.com/growthbook/growthbook-flutter/commit/1b084c9c0c11d5ab2176433b7fa8c29a94dde6b9))
* adjust dependencies for alpha release compatible with Flutter 3.22.3 ([d97777d](https://github.com/growthbook/growthbook-flutter/commit/d97777dd5fc23154749ca4ef08ba0fd1f47737ac))

## [4.0.0](https://github.com/growthbook/growthbook-flutter/compare/v3.9.14...v4.0.0) (2025-07-30)


### ⚠ BREAKING CHANGES

* include .g.dart files in published packages

### Bug Fixes

* add setup, build_runner to publish workflow ([963503c](https://github.com/growthbook/growthbook-flutter/commit/963503c4a93c7f5d752a469891f67ba950c84fcf))
* analyzer issues ([226ee7f](https://github.com/growthbook/growthbook-flutter/commit/226ee7f55b9fde8a8a24927e7f3b944197a96710))
* detached HEAD ([f8264d9](https://github.com/growthbook/growthbook-flutter/commit/f8264d97ef771d15777f94beb8828484b820e9ff))
* include .g.dart files in published packages ([f2f64fe](https://github.com/growthbook/growthbook-flutter/commit/f2f64fea1c22c427639bb94580c5f72702a1ace3))
* include .g.dart files in published packages ([f2f64fe](https://github.com/growthbook/growthbook-flutter/commit/f2f64fea1c22c427639bb94580c5f72702a1ace3))
* include .g.dart files in published packages ([ef12356](https://github.com/growthbook/growthbook-flutter/commit/ef12356baf41a8da3f9f59abafe02ca4ea67ca7c))
* update dart SDK constraint to &gt;=3.3.0 ([00973d7](https://github.com/growthbook/growthbook-flutter/commit/00973d7d473a1a675e2adc4362ff3b6e71b3ea59))
* update Flutter version to 3.24.0 ([c34afb5](https://github.com/growthbook/growthbook-flutter/commit/c34afb5698b3c651ff84b32a4426393a4e60f8bf))
* update Flutter version to 3.27.0 and upgrade build_runner to ^2.4.14 ([cfcc146](https://github.com/growthbook/growthbook-flutter/commit/cfcc146d616359a0bcb67ec393d9b188c8ffdbed))

## [3.9.14](https://github.com/growthbook/growthbook-flutter/compare/v3.9.13...v3.9.14) (2025-07-24)


### Bug Fixes

* bug fixes for eval & sticky bucketing ([d85d4dd](https://github.com/growthbook/growthbook-flutter/commit/d85d4dd4f629510a5ae89c396753dd967fa924d3))
* release template  ([33af84a](https://github.com/growthbook/growthbook-flutter/commit/33af84a6f35a98a9fb85a96ce10b9c2e085b8147))

## [3.9.13](https://github.com/growthbook/growthbook-flutter/compare/v3.9.12...v3.9.13) (2025-07-24)


### Bug Fixes

* bug fixes ([b0fe046](https://github.com/growthbook/growthbook-flutter/commit/b0fe046aa6ccb9eebc84988335839c28c02c2ef8))
* bug fixes for eval & sticky bucketing ([d85d4dd](https://github.com/growthbook/growthbook-flutter/commit/d85d4dd4f629510a5ae89c396753dd967fa924d3))
* release template  ([33af84a](https://github.com/growthbook/growthbook-flutter/commit/33af84a6f35a98a9fb85a96ce10b9c2e085b8147))

# 3.9.12
-   update version of Growthbook Flutter SDK
 -  All methods now use a single _evaluationContext that includes sticky bucket data.
 -  refresh() now also synchronizes this context.
 -  Sticky bucketing now works correctly at all times.

## [3.9.11](https://github.com/growthbook/growthbook-flutter/compare/v3.9.10...v3.9.11) (2025-06-19)

### Bug Fixes

* type conversions ([4324001](https://github.com/growthbook/growthbook-flutter/commit/4324001ad1d1cbf3839eec05cc50ae9d33f3bf88))

# 3.9.10
- Moved TrackData to constant.dart to ensure it is publicly accessible and can be imported correctly without relying on internal paths.
- Updated project functionality to align with version 0.7.1 change log:
- Added feature rule ID to the FeatureResult object and updated all related test cases.
- Added new tests for pre-requisite edge cases.
- Ensured only known properties are copied from feature rules to experiments.
- Expanded evalCondition tests to cover null/false edge cases.
- Added test cases for URL redirects.

# 3.9.9
- Enable Multi Context Support

# 3.9.8
- Fix SSE connection
- Fix building feature url
- Create separate method autorefresh for SSE functionality

# 3.9.7
- Update hash function to get same result on web & mobile.

# 3.9.6
- Fixed issue with fallback attribute ignoring when needed.

# 3.9.5
- Add subscription logic
- Fix issue with null handling
- Fix hashing on web
- Update cache saving logic

# 3.9.4
- New Operators $inGroup and $notInGroup to check Saved Groups by reference
- Add argument to evalCondition for definition of Saved Groups
- Add test cases for evalCondition, feature, and run using the new operators

# 3.9.3
- Support Caching Manager on Flutter Web
- Remove a broken test case
- Add equatable for StickyAssignmentsDocument
- Add different type of exception handling for get features request

# 3.9.2
- Allowing multiple keys on a single level, even with operators like $or
- Add feature usage callback
- isOn and evalFeature methods to GrowthBookSDK
- Add tracking callback and feature usage callback tests
  
# 3.9.1
- v0.6.0: Tweak to isIncludedInRollout to handle an edge case when coverage is zero. Also added test case for this
- v0.6.0: Remove versionCompare test cases (these are now just included as part of evalCondition)
- v0.6.0: Add id property to feature rules (reserved for future use)
- Add common tests and make fixes

# 3.9.0
- Expose dio client to enable overrideable
- Export as independent method listenAndRetry
- To runnable on Web, use Utf8Encoder or Utf8Decoder instead of utf8.encode or utf8.decode
- Export experiment result

# 3.8.0+0
- add StickyBucketing test cases

# 3.7.0+0
- Remote Evaluation

# 3.6.0+0
- onInitializationFailure callback

# 3.5.0+0
- generating padded version strings
- extension StringComparison for comparing strings lexicographically
- Sticky Bucket logic

# 3.4.0+0
- sse connection background sync

# 3.3.0+0
- cache manager and set refresh handler

# 3.2.0+0
- parentConditions property to GBExperiment and GBFeature

# 3.1.0+0

- v0.2.1: Incorporated Test Case for Null HashAttribute:
- Introduced a new test case to handle scenarios where an experiment's hashAttribute is null, ensuring comprehensive coverage of potential conditions
- Enforced a new test case to manage instances where an experiment's coverage is set to 0, ensuring robust handling of edge cases.
- Add featureId to ExperimentResult Object:
- ExperimentResult object by incorporating featureId, enriching the dataset for improved analysis and tracking capabilities.
- sse client
- added support streaming update
- prepareFeaturesData optimization
- attribute and hashVersion nullable at GBFilter
- v0.2.1: Add test case for when an experiment's hashAttribute is null
- v0.2.2: Add test case for when an experiment's hashAttribute is an integer
- v0.2.3: Implemented Test Case for Zero Coverage
- v0.2.3: Add test case for when an experiment's coverage is set to 0
- v0.4.0: New hashVersion, ranges, meta, filters, seed, name, and phase properties of Experiments:
- v0.4.1: hash function now returns null instead of -1 when an invalid hashVersion is specified
- v0.4.2: Add test cases when targeting condition value is null
- added decrypt function and set of test cases
- v0.5.0: Add support for new version string comparison operators ($veq, $vne, $vgt, $vgte, $vlt, $vlte) and new paddedVersionString helper function
- v0.5.0: New isIn helper function for conditions, plus new evalCondition test cases for $in and $nin operators when attribute is an array
- v0.5.1: Add 2 new test cases for matching on a $groups array attribute
- v0.5.2: Add 3 new test cases for comparison operators to handle more edge cases
- setEncryptedFeatures method
- Integrated CI/CD functionality, enhancing security and automation in the development pipeline

## 3.0.0+0
- Fixes [issue](https://github.com/alippo-com/GrowthBook-SDK-Flutter/issues/47)

## 2.1.0+0
- Fixes [issue](https://github.com/alippo-com/GrowthBook-SDK-Flutter/issues)

## 2.0.1+0
- Fixes [issue](https://github.com/alippo-com/GrowthBook-SDK-Flutter/issues/36) caused by analyzer.

## 2.0.0+0
- solves [#32](https://github.com/alippo-com/GrowthBook-SDK-Flutter/issues/32).

## 1.2.0+0
 - Breaking change: Made initialization of sdk asynchronous.
 - Added run method to Evaluate experiment. 
 - Removed SDKBuilder. 

## 1.1.2
- Fixed `feature` evaluation on string comparison.

## 1.1.1
- Fixed `condition` evaluation while attribute/s is/are null. 

## 1.1.0
- Migrated to dart 2.17.2.
- fix: Data parsing problem.
- Moved to json-serializable from manual one.
- Removed dependency: Enhanced Enum.
- fix: String comparison assessment.
- Added new test cases for string comparison.
- Changed `attr` type for `evaluateCondition`.

## 1.0.0+1
- First Release Version.
- AB Testing.
- Feature Flag.
- Percentage RollOut.
