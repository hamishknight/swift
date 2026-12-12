//===--- CompilerArgsMenu.swift - Compiler arguments the mutator draws ----===//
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

extension CompilerArgs {
  /// The compiler arguments that the mutator draws for each mutant.
  struct Menu {
    /// The entries, in the order they are drawn. An entry's conditions can read what earlier entries drew.
    var entries: [Entry]
  }
}

// MARK: - Entries

extension CompilerArgs.Menu {
  /// A set of alternative arguments, of which a draw picks at most one.
  struct Entry {
    /// The alternatives. Their weights sum to at most 1; the rest is the chance of picking none.
    var choices: [Choice]

    /// What must hold for the entry to be drawn.
    var conditions: [Condition]

    init(_ choices: [Choice], when conditions: [Condition] = []) {
      self.choices = choices
      self.conditions = conditions
    }

    /// An entry with one alternative, picked with probability `weight`.
    init(_ weight: Double, _ setting: CompilerArgs.Setting, _ tokens: String..., when conditions: [Condition] = []) {
      self.init([Choice(weight, setting, tokens)], when: conditions)
    }

    /// An entry with one alternative that sets several settings and features, picked with probability `weight`.
    init(
      _ weight: Double,
      settings: [CompilerArgs.Setting: [String]],
      features: [CompilerArgs.Feature] = [],
      when conditions: [Condition] = []
    ) {
      self.init([Choice(weight, settings: settings, features: features)], when: conditions)
    }

    /// An entry that enables `feature` with probability `weight`.
    init(_ weight: Double, _ feature: CompilerArgs.Feature) {
      self.init([Choice(weight, features: [feature])])
    }
  }

  /// One alternative of an ``Entry``.
  struct Choice {
    var weight: Double
    var settings: [CompilerArgs.Setting: [String]] = [:]
    var features: [CompilerArgs.Feature] = []

    init(_ weight: Double, _ setting: CompilerArgs.Setting, _ tokens: String...) {
      self.init(weight, setting, tokens)
    }

    init(_ weight: Double, _ setting: CompilerArgs.Setting, _ tokens: [String]) {
      self.weight = weight
      self.settings = [setting: tokens]
    }

    init(
      _ weight: Double,
      settings: [CompilerArgs.Setting: [String]] = [:],
      features: [CompilerArgs.Feature] = []
    ) {
      self.weight = weight
      self.settings = settings
      self.features = features
    }
  }

  /// A requirement on the arguments drawn so far, or on the input.
  enum Condition {
    /// The harness runs one job with every buffer and no primary file.
    case wholeModuleJob

    /// The harness runs a `-primary-file` job for each buffer.
    case primaryFileJobs

    case jobKind(CompilerArgs.JobKind)
    case notJobKind(CompilerArgs.JobKind)

    /// The job writes a whole module: it is an emit-module job, or a whole-module compile job with
    /// `-emit-module-path`.
    case emitsModule

    case optimized, unoptimized
    case has(CompilerArgs.Setting)
    case lacks(CompilerArgs.Setting)
    case languageModeBelow6
  }

  /// What a draw knows about the input.
  struct Context {
    var bufferCount: Int
  }
}

extension CompilerArgs.Menu.Entry {
  /// Whether `args` already set something that this entry would set.
  func isSet(by args: CompilerArgs) -> Bool {
    choices.contains { choice in
      choice.settings.keys.contains { args.settings[$0] != nil }
        || choice.features.contains { args.hasFeature($0.name) }
    }
  }

  /// One of the choices, or nil for none.
  func choose(using random: inout some RandomNumberGenerator) -> CompilerArgs.Menu.Choice? {
    var remaining = Double.random(in: 0..<1, using: &random)
    for choice in choices {
      if remaining < choice.weight {
        return choice
      }
      remaining -= choice.weight
    }
    return nil
  }
}

extension CompilerArgs.Menu.Condition {
  func holds(for args: CompilerArgs, in context: CompilerArgs.Menu.Context) -> Bool {
    switch self {
    case .wholeModuleJob: !args.usesPrimaryFileJobs(bufferCount: context.bufferCount)
    case .primaryFileJobs: args.usesPrimaryFileJobs(bufferCount: context.bufferCount)
    case .jobKind(let kind): args.jobKind == kind
    case .notJobKind(let kind): args.jobKind != kind
    case .emitsModule:
      !args.usesPrimaryFileJobs(bufferCount: context.bufferCount)
        && (args.jobKind != .compile || args.settings[.emitModulePath] != nil)
    case .optimized: args.isOptimized
    case .unoptimized: !args.isOptimized
    case .has(let setting): args.settings[setting] != nil
    case .lacks(let setting): args.settings[setting] == nil
    case .languageModeBelow6: args.swiftVersion != .v6
    }
  }
}

// MARK: - Drawing

extension CompilerArgs {
  /// These arguments, plus a draw from `menu` for every entry that they do not set already.
  ///
  /// The result always has `-sil-verify-all`. With NewMoveChecker it also has opaque values on, unless these
  /// arguments set opaque values.
  func drawing(
    from menu: Menu = .standard,
    context: Menu.Context,
    using random: inout some RandomNumberGenerator
  ) -> CompilerArgs {
    var result = self
    for entry in menu.entries where !entry.isSet(by: result) {
      guard entry.conditions.allSatisfy({ $0.holds(for: result, in: context) }) else {
        continue
      }
      guard let choice = entry.choose(using: &random) else {
        continue
      }
      result.settings.merge(choice.settings) { current, _ in current }
      result.features += choice.features.filter { !result.hasFeature($0.name) }
    }
    if result.settings[.silVerifyAll] == nil {
      result.settings[.silVerifyAll] = ["-sil-verify-all"]
    }
    // NewMoveChecker turns on lifetime resolution, which makes opaque values the default.
    if result.hasFeature("NewMoveChecker") && result.settings[.opaqueValues] == nil {
      result.settings[.opaqueValues] = ["-enable-sil-opaque-values"]
    }
    return result
  }
}

// MARK: - The standard menu

extension CompilerArgs.Menu {
  /// The menu that every mutation draws from.
  ///
  /// Combinations of arguments follow what the production build systems produce, so that a crash is one that users
  /// can hit. Arguments that no build system produces, such as experimental features and frontend testing flags, are
  /// still drawn, because they check features before they are on by default.
  ///
  /// Each weight is chosen so that the share of mutants that run an argument matches the plan's rate for it. An
  /// entry with a condition draws with rate / P(condition), e.g. the hermetic seal flags run in 3% of mutants, and
  /// library evolution is off in 60%, so they draw with 0.05.
  static let standard = Self(entries: [
    // The language mode comes first, because a later condition reads it.
    Entry([
      Choice(0.55, .languageMode, "-language-mode", "6"),
      Choice(0.25, .languageMode, "-language-mode", "5"),
      Choice(0.10, .languageMode, "-language-mode", "future"),
      Choice(0.05, .languageMode, "-language-mode", "4.2"),
      Choice(0.05, .languageMode, "-language-mode", "4"),
    ]),
    Entry([
      Choice(0.50, .optimization, "-O"),
      Choice(0.18, .optimization, "-Osize"),
      Choice(0.02, .optimization, "-Ounchecked"),
    ]),
    Entry([
      Choice(0.25, .debugInfo, "-g"),
      Choice(0.03, .debugInfo, "-gline-tables-only"),
      Choice(0.03, .debugInfo, "-gdwarf-types"),
    ]),
    // The driver adds this to every job with debug info at -Onone.
    Entry(
      1,
      .anonymousContextMangledNames,
      "-enable-anonymous-context-mangled-names",
      when: [.has(.debugInfo), .unoptimized]
    ),
    Entry([
      Choice(0.04, .sanitizer, "-sanitize=address"),
      Choice(0.03, .sanitizer, "-sanitize=thread"),
      Choice(0.02, .sanitizer, "-sanitize=undefined"),
      Choice(0.01, .sanitizer, "-sanitize=address,undefined"),
    ]),
    // NewMoveChecker (0.10) forces opaque values on, so 0.10 + 0.90 * 0.67 = 0.70 of mutants run with them.
    Entry(0.67, .opaqueValues, "-enable-sil-opaque-values"),

    // The job kind. The harness's -o names an emit-module job's module, as in the driver's emit-module job. Library
    // evolution comes first, because InstallAPI needs it.
    Entry(0.40, .libraryEvolution, "-enable-library-evolution"),
    Entry(
      0.05,
      settings: [
        .emitModule: ["-emit-module"],
        .skipNonInlinableFunctionBodies: ["-experimental-skip-non-inlinable-function-bodies"],
      ],
      when: [.has(.libraryEvolution), .has(.parseAsLibrary), .lacks(.mode)]
    ),
    Entry([
      Choice(0.70, .mode, "-emit-ir"),
      Choice(
        0.10,
        settings: [
          .emitModule: ["-emit-module"],
          .skipNonInlinableFunctionBodiesWithoutTypes: [
            "-experimental-skip-non-inlinable-function-bodies-without-types"
          ],
        ]
      ),
      Choice(
        0.20,
        settings: [
          .emitModule: ["-emit-module"],
          .skipAllFunctionBodies: ["-experimental-skip-all-function-bodies"],
          .allowErrors: ["-experimental-allow-module-with-compiler-errors"],
          .emptyABIDescriptor: ["-empty-abi-descriptor"],
        ]
      ),
    ]),
    // Index preparation type-checks lazily unless the target turns it off, and skips non-exportable decls unless the
    // target enables testing. InstallAPI type-checks lazily only when the target opts in.
    Entry(0.10, .enableTesting, "-enable-testing"),
    Entry(
      0.90,
      settings: [
        .lazyTypecheck: ["-experimental-lazy-typecheck"],
        .skipNonExportableDecls: ["-experimental-skip-non-exportable-decls"],
      ],
      when: [.jobKind(.indexPreparation), .lacks(.enableTesting)]
    ),
    Entry(
      0.90,
      .lazyTypecheck,
      "-experimental-lazy-typecheck",
      when: [.jobKind(.indexPreparation), .has(.enableTesting)]
    ),
    Entry(
      0.50,
      settings: [
        .lazyTypecheck: ["-experimental-lazy-typecheck"],
        .skipNonExportableDecls: ["-experimental-skip-non-exportable-decls"],
      ],
      when: [.jobKind(.installAPI)]
    ),

    // Outputs. The driver gives a -primary-file job none of the module's outputs, so a compile job only writes them
    // as a whole-module job.
    Entry(0.50, .emitModulePath, "-emit-module-path", "/dev/null", when: [.jobKind(.compile), .wholeModuleJob]),
    // The driver writes the source info and the doc with every module. InstallAPI skips the doc.
    Entry(1, .moduleSourceInfo, "-emit-module-source-info-path", "/dev/null", when: [.emitsModule]),
    Entry(1, .moduleDoc, "-emit-module-doc-path", "/dev/null", when: [.emitsModule, .notJobKind(.installAPI)]),
    // The driver writes the private interface with the public one, and the package interface too when the module has
    // a package name.
    Entry(
      0.75,
      settings: [
        .moduleInterface: ["-emit-module-interface-path", "/dev/null"],
        .privateModuleInterface: ["-emit-private-module-interface-path", "/dev/null"],
      ],
      when: [.emitsModule, .has(.libraryEvolution)]
    ),
    Entry(0.20, .packageName, "-package-name", "Pkg"),
    Entry(
      1,
      .packageModuleInterface,
      "-emit-package-module-interface-path",
      "/dev/null",
      when: [.has(.moduleInterface), .has(.packageName)]
    ),
    Entry(0.45, .cxxInterop, "-cxx-interoperability-mode=default"),
    Entry(0.80, .clangHeader, "-emit-clang-header-path", "/dev/null", when: [.emitsModule, .has(.cxxInterop)]),
    Entry(0.05, .clangHeader, "-emit-clang-header-path", "/dev/null", when: [.emitsModule, .lacks(.cxxInterop)]),
    Entry(
      [
        Choice(0.70, .clangHeaderMinAccess, "-emit-clang-header-min-access", "internal"),
        Choice(0.30, .clangHeaderMinAccess, "-emit-clang-header-min-access", "public"),
      ],
      when: [.has(.clangHeader)]
    ),
    // Writing a TBD without an install name aborts in TBDGen.cpp; every test that writes one passes an install name.
    // InstallAPI writes a TBD for a dylib, and index preparation never writes one.
    Entry(
      0.80,
      settings: [.tbd: ["-emit-tbd-path", "/dev/null"], .tbdInstallName: ["-tbd-install_name", "main"]],
      when: [.jobKind(.installAPI)]
    ),
    Entry(
      0.10,
      settings: [.tbd: ["-emit-tbd-path", "/dev/null"], .tbdInstallName: ["-tbd-install_name", "main"]],
      when: [.emitsModule, .notJobKind(.indexPreparation)]
    ),
    // Reference dependencies are per primary file. An asserts build reads the graph back after writing it, which fails
    // for /dev/null. The harness keeps outputs in memory, so this path never reaches disk.
    Entry(
      0.30,
      .referenceDependencies,
      "-emit-reference-dependencies-path",
      "/tmp/swift-fuzzer/primary.swiftdeps",
      when: [.primaryFileJobs]
    ),
    Entry(0.05, .apiDescriptor, "-emit-api-descriptor-path", "/dev/null", when: [.emitsModule]),
    // On Darwin, the driver writes an ABI descriptor with every module, and an empty one without library evolution.
    Entry(
      1,
      settings: [
        .abiDescriptor: ["-emit-abi-descriptor-path", "/dev/null"],
        .emptyABIDescriptor: ["-empty-abi-descriptor"],
      ],
      when: [.emitsModule, .lacks(.libraryEvolution)]
    ),
    Entry(1, .abiDescriptor, "-emit-abi-descriptor-path", "/dev/null", when: [.emitsModule]),

    // SIL and IRGen options.
    // Xcode previews pass these four flags together, only at -Onone and without the thread sanitizer. The condition
    // excludes every sanitizer, because the menu draws them as one setting.
    Entry(
      0.18,
      settings: [
        .implicitDynamic: ["-enable-implicit-dynamic"],
        .privateImports: ["-enable-private-imports"],
        .dynamicReplacementChaining: ["-enable-dynamic-replacement-chaining"],
        .previousImplementationCalls: ["-disable-previous-implementation-calls-in-dynamic-replacements"],
      ],
      when: [.unoptimized, .lacks(.sanitizer)]
    ),
    Entry(0.05, .exclusivity, "-enforce-exclusivity=unchecked"),
    Entry(0.05, .actorDataRaceChecks, "-enable-actor-data-race-checks"),
    Entry(0.03, .assumeSingleThreaded, "-assume-single-threaded"),
    Entry(0.03, .lexicalLifetimes, "-enable-lexical-lifetimes=false"),
    Entry(0.03, .copyPropagation, "-enable-copy-propagation"),
    // Cross-module optimization only runs in a whole-module job of a non-resilient module. Aggressive CMO with a TBD
    // is an error in FrontendTool.cpp.
    Entry(
      0.12,
      .crossModuleOptimization,
      "-cross-module-optimization",
      when: [.jobKind(.compile), .wholeModuleJob, .lacks(.libraryEvolution), .lacks(.tbd)]
    ),
    // The driver adds default CMO to an optimized compile job, unless the job has aggressive CMO.
    Entry(
      0.18,
      .defaultCMO,
      "-enable-default-cmo",
      when: [
        .jobKind(.compile), .wholeModuleJob, .optimized, .lacks(.libraryEvolution), .lacks(.crossModuleOptimization),
      ]
    ),
    Entry(0.03, .typeLayout, "-enable-type-layout"),
    // Swift Build's layout string setting passes both flags and both features.
    Entry(
      0.03,
      settings: [
        .layoutStringValueWitnesses: ["-enable-layout-string-value-witnesses"],
        .layoutStringValueWitnessesInstantiation: ["-enable-layout-string-value-witnesses-instantiation"],
      ],
      features: [.experimental("LayoutStringValueWitnesses"), .experimental("LayoutStringValueWitnessesInstantiation")]
    ),
    Entry(0.03, .reflectionMetadata, "-disable-reflection-metadata"),
    // The driver expands -experimental-hermetic-seal-at-link to these four flags, and rejects it with library
    // evolution.
    Entry(
      0.05,
      settings: [
        .llvmVFE: ["-enable-llvm-vfe"],
        .llvmWME: ["-enable-llvm-wme"],
        .conditionalRuntimeRecords: ["-conditional-runtime-records"],
        .internalizeAtLink: ["-internalize-at-link"],
      ],
      when: [.lacks(.libraryEvolution)]
    ),
    Entry(0.02, .moveInoutStackProtector, "-enable-move-inout-stack-protector"),
    Entry(0.02, .stackProtector, "-disable-stack-protector"),
    Entry(0.02, .calleeAllocatedCoroABI, "-disable-callee-allocated-coro-abi"),
    Entry(
      0.05,
      settings: [
        .profileGenerate: ["-profile-generate"],
        .profileCoverageMapping: ["-profile-coverage-mapping"],
      ]
    ),

    // Language features. A feature that gates syntax or an attribute only changes inputs that use it, so it can have
    // a high weight.
    Entry(0.25, .experimental("Lifetimes")),
    Entry(0.05, .experimental("LifetimeDependence")),
    Entry(0.25, .experimental("CoroutineAccessors")),
    Entry(0.15, .experimental("TupleConformances")),
    Entry(0.15, .experimental("AddressableParameters")),
    Entry(0.10, .experimental("AddressableTypes")),
    Entry(0.10, .experimental("RawLayout")),
    Entry(0.10, .experimental("StaticAssert")),
    Entry(0.10, .experimental("ReferenceBindings")),
    Entry(0.10, .experimental("KeyPathWithMethodMembers")),
    Entry(0.10, .experimental("FullTypedThrows")),
    Entry(0.10, .experimental("OnceFunctions")),
    Entry(0.10, .experimental("NewMoveChecker")),
    // ASTGen replaces the C++ parser for every input, so the C++ parser sees the other 75% of mutants.
    Entry(0.25, .experimental("ParserASTGen")),
    Entry(
      [
        "SameElementRequirements", "ExtendedSpecializedAttribute", "Reparenting", "ScopeRestrictions",
        "DoExpressions", "ThenStatements", "LiteralExpressions", "CompileTimeValues", "ImplicitSome",
        "NoncopyableCasting",
      ].map { Choice(0.015, features: [.experimental($0)]) }
    ),
    Entry(0.15, .upcoming("NonisolatedNonsendingByDefault")),
    Entry(0.10, .upcoming("InferIsolatedConformances")),
    // One of these, in migration mode for 1 in 4 of the features that support it.
    Entry([
      Choice(0.01875, features: [.upcoming("ExistentialAny")]),
      Choice(0.00625, features: [.upcoming("ExistentialAny", migrates: true)]),
      Choice(0.01875, features: [.upcoming("MemberImportVisibility")]),
      Choice(0.00625, features: [.upcoming("MemberImportVisibility", migrates: true)]),
      Choice(0.025, features: [.upcoming("InternalImportsByDefault")]),
      Choice(0.025, features: [.upcoming("ImmutableWeakCaptures")]),
    ]),

    // Type checking.
    Entry(0.10, .defaultIsolation, "-default-isolation", "MainActor"),
    // Mode 6 ignores -strict-concurrency. Modes below 6 are 0.35 of mutants.
    Entry(
      [
        Choice(0.29, .strictConcurrency, "-strict-concurrency=complete"),
        Choice(0.14, .strictConcurrency, "-strict-concurrency=targeted"),
      ],
      when: [.languageModeBelow6]
    ),
    Entry(0.10, .strictMemorySafety, "-strict-memory-safety"),
    Entry(0.10, .availabilityChecking, "-disable-availability-checking"),
    // lit passes this to every test; without it the frontend never runs typo correction.
    Entry(0.25, .typoCorrection, "-typo-correction-limit", "10"),
  ])
}
