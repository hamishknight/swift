//===--- CompilerArgs.swift - Compiler arguments of a fuzzer input --------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftSyntax
import SwiftSyntaxFuzzing

/// The compiler arguments of a fuzzer input.
///
/// The arguments that ``Setting`` and ``Feature`` describe are parsed into their own fields, so the mutator can tell
/// which of them an input sets. Every other argument is kept as written.
struct CompilerArgs: Hashable {
  /// The tokens of each setting that the arguments set.
  var settings: [Setting: [String]] = [:]

  /// The language features that the arguments enable, in order and without duplicate names.
  var features: [Feature] = []

  /// The arguments that are neither settings nor features, in order.
  var unknown: [String] = []
}

// MARK: - Settings

extension CompilerArgs {
  /// An argument, or a group of arguments of which the frontend uses one, that the mutator recognizes.
  enum Setting: CaseIterable, Hashable {
    case languageMode, optimization, debugInfo, anonymousContextMangledNames, sanitizer, opaqueValues

    case mode, emitModule, skipAllFunctionBodies, skipNonInlinableFunctionBodies
    case skipNonInlinableFunctionBodiesWithoutTypes, skipNonExportableDecls

    case emitModulePath, libraryEvolution, moduleInterface, privateModuleInterface, packageName
    case packageModuleInterface, cxxInterop, clangHeader, clangHeaderMinAccess, tbd, tbdInstallName,
      referenceDependencies
    case moduleSourceInfo, moduleDoc, apiDescriptor, abiDescriptor, emptyABIDescriptor

    case enableTesting, implicitDynamic, privateImports, dynamicReplacementChaining, previousImplementationCalls
    case exclusivity, actorDataRaceChecks, assumeSingleThreaded, lexicalLifetimes
    case copyPropagation, defaultCMO, crossModuleOptimization, typeLayout, layoutStringValueWitnesses
    case layoutStringValueWitnessesInstantiation, reflectionMetadata, conditionalRuntimeRecords, llvmVFE, llvmWME
    case internalizeAtLink, moveInoutStackProtector, stackProtector
    case calleeAllocatedCoroABI, profileGenerate, profileCoverageMapping

    case defaultIsolation, strictConcurrency, strictMemorySafety, availabilityChecking, typoCorrection
    case lazyTypecheck, allowErrors, parseAsLibrary, silVerifyAll
  }

  /// How a ``Setting`` is written on the command line.
  enum Spelling {
    /// One of these tokens.
    case flag([String])

    /// A token that is `name`, or `name` followed by `=` or `:` and a value.
    case joined(String)

    /// One of these flags, then a value in the next token. The first flag is the canonical spelling.
    case separate([String])

    func matches(_ arg: String) -> Bool {
      switch self {
      case .flag(let names), .separate(let names):
        return names.contains(arg)
      case .joined(let name):
        return arg == name || arg.hasPrefix(name + "=") || arg.hasPrefix(name + ":")
      }
    }
  }
}

extension CompilerArgs.Setting {
  var spelling: CompilerArgs.Spelling {
    switch self {
    case .languageMode: .separate(["-language-mode", "-swift-version"])
    case .optimization: .flag(["-Onone", "-O", "-Osize", "-Ounchecked"])
    case .debugInfo: .flag(["-g", "-gline-tables-only", "-gdwarf-types", "-gnone"])
    case .anonymousContextMangledNames: .flag(["-enable-anonymous-context-mangled-names"])
    case .sanitizer: .joined("-sanitize")
    case .opaqueValues: .flag(["-enable-sil-opaque-values", "-disable-sil-opaque-values"])
    // The frontend's mode flags that compile the inputs. The frontend uses the last mode flag.
    case .mode:
      .flag([
        "-emit-ir", "-emit-irgen", "-emit-object", "-c", "-emit-assembly", "-S", "-emit-bc", "-emit-sil",
        "-emit-silgen", "-emit-silgen-ossa", "-emit-lowered-sil", "-emit-sib", "-emit-sibgen", "-parse",
        "-resolve-imports", "-typecheck", "-dump-parse", "-dump-ast", "-print-ast",
      ])
    // Not a mode flag: with a mode flag, it adds a module output.
    case .emitModule: .flag(["-emit-module"])
    case .skipAllFunctionBodies: .flag(["-experimental-skip-all-function-bodies"])
    case .skipNonInlinableFunctionBodies: .flag(["-experimental-skip-non-inlinable-function-bodies"])
    case .skipNonInlinableFunctionBodiesWithoutTypes:
      .flag(["-experimental-skip-non-inlinable-function-bodies-without-types"])
    case .skipNonExportableDecls: .flag(["-experimental-skip-non-exportable-decls"])
    case .emitModulePath: .separate(["-emit-module-path"])
    case .libraryEvolution: .flag(["-enable-library-evolution"])
    case .moduleInterface: .separate(["-emit-module-interface-path"])
    case .privateModuleInterface: .separate(["-emit-private-module-interface-path"])
    case .packageName: .separate(["-package-name"])
    case .packageModuleInterface: .separate(["-emit-package-module-interface-path"])
    case .cxxInterop: .joined("-cxx-interoperability-mode")
    // The frontend treats -emit-objc-header-path as an alias.
    case .clangHeader: .separate(["-emit-clang-header-path", "-emit-objc-header-path"])
    case .clangHeaderMinAccess: .separate(["-emit-clang-header-min-access"])
    case .tbd: .separate(["-emit-tbd-path"])
    case .tbdInstallName: .separate(["-tbd-install_name"])
    case .referenceDependencies: .separate(["-emit-reference-dependencies-path"])
    case .moduleSourceInfo: .separate(["-emit-module-source-info-path"])
    case .moduleDoc: .separate(["-emit-module-doc-path"])
    case .apiDescriptor: .separate(["-emit-api-descriptor-path"])
    case .abiDescriptor: .separate(["-emit-abi-descriptor-path"])
    case .emptyABIDescriptor: .flag(["-empty-abi-descriptor"])
    case .enableTesting: .flag(["-enable-testing"])
    case .implicitDynamic: .flag(["-enable-implicit-dynamic"])
    case .privateImports: .flag(["-enable-private-imports"])
    case .dynamicReplacementChaining: .flag(["-enable-dynamic-replacement-chaining"])
    case .previousImplementationCalls: .flag(["-disable-previous-implementation-calls-in-dynamic-replacements"])
    case .exclusivity: .joined("-enforce-exclusivity")
    case .actorDataRaceChecks: .flag(["-enable-actor-data-race-checks", "-disable-actor-data-race-checks"])
    case .assumeSingleThreaded: .flag(["-assume-single-threaded"])
    case .lexicalLifetimes: .joined("-enable-lexical-lifetimes")
    case .copyPropagation: .joined("-enable-copy-propagation")
    case .defaultCMO: .flag(["-enable-default-cmo"])
    case .crossModuleOptimization: .flag(["-cross-module-optimization"])
    case .typeLayout: .flag(["-enable-type-layout", "-disable-type-layout"])
    case .layoutStringValueWitnesses: .flag(["-enable-layout-string-value-witnesses"])
    case .layoutStringValueWitnessesInstantiation: .flag(["-enable-layout-string-value-witnesses-instantiation"])
    case .reflectionMetadata: .flag(["-disable-reflection-metadata", "-reflection-metadata-for-debugger-only"])
    case .conditionalRuntimeRecords: .flag(["-conditional-runtime-records"])
    case .llvmVFE: .flag(["-enable-llvm-vfe"])
    case .llvmWME: .flag(["-enable-llvm-wme"])
    case .internalizeAtLink: .flag(["-internalize-at-link"])
    case .moveInoutStackProtector: .flag(["-enable-move-inout-stack-protector"])
    case .stackProtector: .flag(["-disable-stack-protector", "-enable-stack-protector"])
    case .calleeAllocatedCoroABI: .flag(["-disable-callee-allocated-coro-abi", "-enable-callee-allocated-coro-abi"])
    case .profileGenerate: .flag(["-profile-generate"])
    case .profileCoverageMapping: .flag(["-profile-coverage-mapping"])
    case .defaultIsolation: .separate(["-default-isolation"])
    case .strictConcurrency: .joined("-strict-concurrency")
    case .strictMemorySafety: .joined("-strict-memory-safety")
    case .availabilityChecking: .flag(["-disable-availability-checking"])
    case .typoCorrection: .separate(["-typo-correction-limit"])
    case .lazyTypecheck: .flag(["-experimental-lazy-typecheck"])
    case .allowErrors: .flag(["-experimental-allow-module-with-compiler-errors"])
    case .parseAsLibrary: .flag(["-parse-as-library"])
    case .silVerifyAll: .flag(["-sil-verify-all"])
    }
  }

  /// The setting that `arg` sets, if any.
  init?(matching arg: String) {
    guard let setting = Self.allCases.first(where: { $0.spelling.matches(arg) }) else {
      return nil
    }
    self = setting
  }
}

// MARK: - Job kinds

extension CompilerArgs {
  /// The kind of frontend job that the arguments run.
  enum JobKind: Hashable {
    /// A job with a mode flag, such as `-emit-ir`: a whole-module job for one buffer, or a `-primary-file` job per
    /// buffer.
    case compile

    /// The emit-module job of an incremental build, which writes the module and its supplementary outputs.
    case emitModule

    /// The emit-module job of an index preparation build, which Xcode and SourceKit-LSP run before they index.
    case indexPreparation

    /// The emit-module job of an InstallAPI build.
    case installAPI
  }

  var jobKind: JobKind {
    guard settings[.emitModule] != nil, settings[.mode] == nil else {
      return .compile
    }
    if settings[.skipAllFunctionBodies] != nil {
      return .indexPreparation
    }
    if settings[.skipNonInlinableFunctionBodies] != nil {
      return .installAPI
    }
    return .emitModule
  }

  /// The arguments of the harness's compile jobs: these arguments, plus `-emit-ir` if they have no action.
  var jobArguments: [String] {
    guard settings[.mode] == nil && settings[.emitModule] == nil else {
      return arguments
    }
    // Only an input that no mutation produced lacks an action, because the menu always draws one.
    var result = self
    result.settings[.mode] = ["-emit-ir"]
    return result.arguments
  }

  /// Whether the harness compiles each of `bufferCount` buffers in its own `-primary-file` job.
  func usesPrimaryFileJobs(bufferCount: Int) -> Bool {
    // An emit-module job has no primary file.
    bufferCount > 1 && jobKind == .compile
  }

  /// Whether the optimization level is not `-Onone`.
  var isOptimized: Bool {
    settings[.optimization].map { $0 != ["-Onone"] } ?? false
  }
}

// MARK: - SourceKit requests

extension CompilerArgs {
  /// The settings that a SourceKit request never has.
  // SourceKit-LSP and Swift Build remove the job kind's flags from a target's arguments, and sourcekitd drops every
  // output.
  private static let settingsNotInSourceKitRequests: Set<Setting> = [
    .emitModule, .skipAllFunctionBodies, .skipNonInlinableFunctionBodies, .skipNonInlinableFunctionBodiesWithoutTypes,
    .skipNonExportableDecls, .lazyTypecheck, .emitModulePath, .moduleInterface, .privateModuleInterface,
    .packageModuleInterface, .clangHeader, .clangHeaderMinAccess, .tbd, .tbdInstallName, .referenceDependencies,
    .moduleSourceInfo, .moduleDoc, .apiDescriptor, .abiDescriptor,
  ]

  /// These arguments as a SourceKit request in the same target gets them. They always type-check and allow errors.
  var sourceKitRequestArguments: [String] {
    var result = self
    for setting in Self.settingsNotInSourceKitRequests {
      result.settings[setting] = nil
    }
    // sourcekitd turns a request's driver arguments into a -typecheck job.
    result.settings[.mode] = ["-typecheck"]
    // SourceKit-LSP and Swift Build take a request's arguments from the index preparation build.
    result.settings[.allowErrors] = ["-experimental-allow-module-with-compiler-errors"]
    return result.arguments
  }
}

// MARK: - Features

extension CompilerArgs {
  /// A language feature that `-enable-experimental-feature` or `-enable-upcoming-feature` enables.
  struct Feature: Hashable {
    enum Kind: Hashable {
      case experimental, upcoming
    }

    var kind: Kind

    /// The name of the feature, without a `:migrate` suffix.
    var name: String

    /// Whether the feature runs in migration mode.
    var migrates = false
  }
}

extension CompilerArgs.Feature.Kind {
  var flag: String {
    switch self {
    case .experimental: "-enable-experimental-feature"
    case .upcoming: "-enable-upcoming-feature"
    }
  }

  init?(flag: String) {
    switch flag {
    case "-enable-experimental-feature": self = .experimental
    case "-enable-upcoming-feature": self = .upcoming
    default: return nil
    }
  }
}

extension CompilerArgs.Feature {
  static func experimental(_ name: String) -> Self {
    Self(kind: .experimental, name: name)
  }

  static func upcoming(_ name: String, migrates: Bool = false) -> Self {
    Self(kind: .upcoming, name: name, migrates: migrates)
  }

  /// The feature that `value`, the value of `kind`'s flag, enables.
  init(kind: Kind, value: String) {
    let suffix = ":migrate"
    if value.hasSuffix(suffix) {
      self.init(kind: kind, name: String(value.dropLast(suffix.count)), migrates: true)
    } else {
      self.init(kind: kind, name: value)
    }
  }

  var arguments: [String] {
    [kind.flag, migrates ? name + ":migrate" : name]
  }
}

// MARK: - Parsing and serialization

extension CompilerArgs {
  /// Features that every input drops. Builtin crashers are not wanted, and the Linux fuzzing build has no embedded
  /// standard library.
  private static let droppedFeatures: Set<String> = ["BuiltinModule", "Embedded"]

  /// Parses `arguments`, dropping what no input may run with:
  /// - `-Xllvm` and its value, because the frontend applies it to process-global LLVM options that no later input
  ///   resets;
  /// - BuiltinModule (also spelled `-enable-builtin-module`) and Embedded;
  /// - a value-taking flag without a value, because the frontend would take the next argument as its value.
  init(parsing arguments: [String]) {
    var idx = arguments.startIndex
    while idx < arguments.endIndex {
      let arg = arguments[idx]
      let next = arguments.index(after: idx)
      let value = next < arguments.endIndex && !arguments[next].hasPrefix("-") ? arguments[next] : nil

      if arg == "-Xllvm" {
        // Its value is an LLVM option, which starts with '-'.
        idx = next < arguments.endIndex ? next + 1 : next
        continue
      }
      if arg == "-enable-builtin-module" {
        idx = next
        continue
      }
      if let kind = Feature.Kind(flag: arg) {
        if let value {
          let feature = Feature(kind: kind, value: value)
          if !Self.droppedFeatures.contains(feature.name) && !hasFeature(feature.name) {
            features.append(feature)
          }
          idx = next + 1
        } else {
          idx = next
        }
        continue
      }
      if let setting = Setting(matching: arg) {
        // A later argument for the same setting replaces an earlier one, as in the frontend.
        if case .separate(let names) = setting.spelling {
          if let value {
            settings[setting] = [names[0], value]
            idx = next + 1
          } else {
            idx = next
          }
        } else {
          settings[setting] = [arg]
          idx = next
        }
        continue
      }
      unknown.append(arg)
      idx = next
    }
  }

  /// The arguments, in a fixed order, so the same arguments always give the same tokens.
  var arguments: [String] {
    Setting.allCases.flatMap { settings[$0] ?? [] } + features.flatMap(\.arguments) + unknown
  }

  /// Each setting and feature, written as one string, e.g. `-language-mode 6`. Unknown arguments are not included.
  var units: [String] {
    Setting.allCases.compactMap { settings[$0]?.joined(separator: " ") }
      + features.map { $0.arguments.joined(separator: " ") }
  }

  func hasFeature(_ name: String) -> Bool {
    features.contains { $0.name == name }
  }
}

// MARK: - Parser configuration

extension CompilerArgs {
  /// The swift-syntax spelling of each compiler feature that gates syntax, as `ASTGen`'s `SourceFile.swift` maps
  /// them.
  private static let parserFeatures: [String: Parser.LanguageFeatures] = [
    "ReferenceBindings": .referenceBindings,
    "ThenStatements": .thenStatements,
    "DoExpressions": .doExpressions,
    "NonescapableTypes": .nonescapableTypes,
    "TrailingComma": .trailingComma,
    "CoroutineAccessors": .coroutineAccessors,
    "OldOwnershipOperatorSpellings": .oldOwnershipOperatorSpellings,
    "KeyPathWithMethodMembers": .keypathWithMethodMembers,
    "BorrowAndMutateAccessors": .borrowAndMutateAccessors,
    "LiteralExpressions": .literalExpressions,
    "OnceFunctions": .onceFunctions,
    "CoroutineFunctions": .coroutineFunctions,
    "ExtendedSpecializedAttribute": .extendedSpecializedAttribute,
    "SingleYieldFunctions": .singleYieldFunctions,
  ]

  /// The parser features that are on in every compile, because the compiler always enables them.
  private static let baselineParserFeatures: Parser.LanguageFeatures = [.nonescapableTypes, .borrowAndMutateAccessors]

  /// Whether `feature` changes what the parser accepts.
  static func gatesSyntax(_ feature: Feature) -> Bool {
    parserFeatures[feature.name] != nil
  }

  /// The language mode that the arguments select.
  var swiftVersion: Parser.SwiftVersion {
    // The frontend's default language mode is 5.
    guard let mode = settings[.languageMode]?.last else {
      return .v5
    }
    switch mode.prefix(while: { $0 != "." }) {
    case "4": return .v4
    case "5": return .v5
    default: return .v6
    }
  }

  var parsesAsLibrary: Bool {
    settings[.parseAsLibrary] != nil
  }

  var languageFeatures: Parser.LanguageFeatures {
    features.reduce(into: Self.baselineParserFeatures) { result, feature in
      if let parserFeature = Self.parserFeatures[feature.name] {
        result.insert(parserFeature)
      }
    }
  }

  /// Parses `source` as the frontend would with these arguments.
  func parse(_ source: String) -> SourceFileSyntax {
    Parser.parse(source: source, swiftVersion: swiftVersion, languageFeatures: languageFeatures)
  }

  /// The configuration of the mutator for the buffer at `bufferIdx`.
  func mutatorConfiguration(forBuffer bufferIdx: Int) -> SyntaxMutator.Configuration {
    // The frontend compiles buffer 0, main.swift, as the main file unless -parse-as-library is passed. Every other
    // buffer is a library file.
    let fileMode: SyntaxMutator.Configuration.FileMode = bufferIdx == 0 && !parsesAsLibrary ? .main : .library
    return SyntaxMutator.Configuration(
      swiftVersion: swiftVersion,
      languageFeatures: languageFeatures,
      fileMode: fileMode
    )
  }

  /// These arguments without each feature that gates syntax, is not in `base`, and gives one of `buffers` parse
  /// errors. For example, DoExpressions rejects `do throws(E) { ... }`.
  func droppingParserFeatures(notIn base: CompilerArgs, thatBreak buffers: [SourceFileSyntax]) -> CompilerArgs {
    let drawn = features.filter { Self.gatesSyntax($0) && !base.hasFeature($0.name) }
    guard !drawn.isEmpty else {
      return self
    }
    var withoutDrawn = self
    withoutDrawn.features.removeAll { drawn.contains($0) }
    // A buffer with errors either way cannot show that a feature breaks it.
    let sources = buffers.map(\.description).filter { !withoutDrawn.parse($0).hasError }
    var result = self
    for feature in drawn {
      var withFeature = withoutDrawn
      withFeature.features.append(feature)
      if sources.contains(where: { withFeature.parse($0).hasError }) {
        result.features.removeAll { $0 == feature }
      }
    }
    return result
  }

  /// These arguments, plus the features of `args` that gate syntax, if `buffer` only parses with them.
  ///
  /// A mutation with such a feature can add its syntax, which then needs the feature in every later mutant.
  func keepingParserFeatures(of args: CompilerArgs, neededBy buffer: SourceFileSyntax) -> CompilerArgs {
    let drawn = args.features.filter { Self.gatesSyntax($0) && !hasFeature($0.name) }
    guard !drawn.isEmpty else {
      return self
    }
    var withoutDrawn = args
    withoutDrawn.features.removeAll { drawn.contains($0) }
    let source = buffer.description
    // A buffer with errors either way does not need the features.
    guard withoutDrawn.parse(source).hasError, !args.parse(source).hasError else {
      return self
    }
    var result = self
    result.features += drawn
    return result
  }
}
