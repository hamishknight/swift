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
    case singleFile, multiFile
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
    case .singleFile: context.bufferCount == 1
    case .multiFile: context.bufferCount > 1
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
  /// Each weight is chosen so that the share of mutants that run an argument matches the plan's rate for it. An
  /// entry with a condition draws with rate / P(condition), e.g. lazy type-checking runs in 15% of mutants, and
  /// library evolution in 40%, so it draws with 0.375.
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
    Entry([
      Choice(0.04, .sanitizer, "-sanitize=address"),
      Choice(0.03, .sanitizer, "-sanitize=thread"),
      Choice(0.02, .sanitizer, "-sanitize=undefined"),
      Choice(0.01, .sanitizer, "-sanitize=address,undefined"),
    ]),
    // NewMoveChecker (0.10) forces opaque values on, so 0.10 + 0.90 * 0.67 = 0.70 of mutants run with them.
    Entry(0.67, .opaqueValues, "-enable-sil-opaque-values"),

    // Outputs. The module interface, the clang header, and the descriptors are only written in whole-module jobs,
    // which single-file inputs get.
    Entry(0.50, .emitModulePath, "-emit-module-path", "/dev/null"),
    Entry(0.40, .libraryEvolution, "-enable-library-evolution"),
    Entry(
      0.75,
      .moduleInterface,
      "-emit-module-interface-path",
      "/dev/null",
      when: [.singleFile, .has(.libraryEvolution)]
    ),
    Entry(
      0.50,
      .privateModuleInterface,
      "-emit-private-module-interface-path",
      "/dev/null",
      when: [.singleFile, .has(.moduleInterface)]
    ),
    Entry(0.20, .packageName, "-package-name", "Pkg"),
    Entry(
      0.30,
      .packageModuleInterface,
      "-emit-package-module-interface-path",
      "/dev/null",
      when: [.singleFile, .has(.libraryEvolution), .has(.packageName)]
    ),
    Entry(0.45, .cxxInterop, "-cxx-interoperability-mode=default"),
    Entry(0.80, .clangHeader, "-emit-clang-header-path", "/dev/null", when: [.singleFile, .has(.cxxInterop)]),
    Entry(0.05, .clangHeader, "-emit-clang-header-path", "/dev/null", when: [.singleFile, .lacks(.cxxInterop)]),
    Entry(
      [
        Choice(0.70, .clangHeaderMinAccess, "-emit-clang-header-min-access", "internal"),
        Choice(0.30, .clangHeaderMinAccess, "-emit-clang-header-min-access", "public"),
      ],
      when: [.has(.clangHeader)]
    ),
    // Writing a TBD without an install name aborts in TBDGen.cpp; every test that writes one passes an install name.
    Entry(
      [
        Choice(
          0.10,
          settings: [.tbd: ["-emit-tbd-path", "/dev/null"], .tbdInstallName: ["-tbd-install_name", "main"]]
        )
      ],
      when: [.singleFile]
    ),
    // Reference dependencies are per primary file, so only multi-file inputs write them.
    Entry(0.30, .referenceDependencies, "-emit-reference-dependencies-path", "/dev/null", when: [.multiFile]),
    Entry(0.10, .moduleSourceInfo, "-emit-module-source-info-path", "/dev/null", when: [.has(.emitModulePath)]),
    Entry(0.10, .moduleDoc, "-emit-module-doc-path", "/dev/null", when: [.has(.emitModulePath)]),
    Entry(0.05, .apiDescriptor, "-emit-api-descriptor-path", "/dev/null", when: [.singleFile]),
    Entry(
      0.10,
      .abiDescriptor,
      "-emit-abi-descriptor-path",
      "/dev/null",
      when: [.singleFile, .has(.emitModulePath)]
    ),

    // SIL and IRGen options.
    Entry(0.10, .enableTesting, "-enable-testing"),
    Entry(0.05, .implicitDynamic, "-enable-implicit-dynamic"),
    Entry(0.05, .exclusivity, "-enforce-exclusivity=unchecked"),
    Entry(0.05, .actorDataRaceChecks, "-enable-actor-data-race-checks"),
    Entry(0.03, .assumeSingleThreaded, "-assume-single-threaded"),
    Entry(0.03, .lexicalLifetimes, "-enable-lexical-lifetimes=false"),
    Entry(0.03, .copyPropagation, "-enable-copy-propagation"),
    // Cross-module optimization only runs in a whole-module job of a non-resilient module.
    Entry(0.083, .defaultCMO, "-enable-default-cmo", when: [.singleFile, .lacks(.libraryEvolution)]),
    Entry(
      0.083,
      .crossModuleOptimization,
      "-cross-module-optimization",
      when: [.singleFile, .lacks(.libraryEvolution)]
    ),
    Entry(0.03, .typeLayout, "-enable-type-layout"),
    // IRGen only uses layout strings when the feature is on too.
    Entry([
      Choice(
        0.03,
        settings: [.layoutStringValueWitnesses: ["-enable-layout-string-value-witnesses"]],
        features: [.experimental("LayoutStringValueWitnesses")]
      )
    ]),
    Entry(0.03, .reflectionMetadata, "-disable-reflection-metadata"),
    Entry(0.03, .conditionalRuntimeRecords, "-conditional-runtime-records"),
    Entry(0.03, .llvmVFE, "-enable-llvm-vfe"),
    Entry(0.03, .llvmWME, "-enable-llvm-wme"),
    Entry(0.02, .moveInoutStackProtector, "-enable-move-inout-stack-protector"),
    Entry(0.02, .stackProtector, "-disable-stack-protector"),
    Entry(0.02, .calleeAllocatedCoroABI, "-disable-callee-allocated-coro-abi"),
    Entry([
      Choice(
        0.05,
        settings: [
          .profileGenerate: ["-profile-generate"],
          .profileCoverageMapping: ["-profile-coverage-mapping"],
        ]
      )
    ]),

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
    // The frontend ignores lazy type-checking without library evolution. It also never type-checks a main file's
    // top-level code, which SILGen then crashes on (compiler_crashers/SILGenFunction-emitIgnoredExpr-9a271f.swift),
    // so only inputs whose files are all library files get it.
    Entry(
      0.375,
      .lazyTypecheck,
      "-experimental-lazy-typecheck",
      when: [.has(.libraryEvolution), .has(.parseAsLibrary)]
    ),
    Entry(0.80, .allowErrors, "-experimental-allow-module-with-compiler-errors"),
  ])
}
