//
//  Fuzzing.swift
//  Swift
//
//  Created by Hamish on 01/06/2025.
//

import SwiftSyntax
import SwiftParser
import SwiftSyntaxFuzzing
import Foundation

final class FuzzingContext {
  private static let maxInputs = 1000
  private var cachedInputs: [FuzzerInput] = []
  private var maxLength: Int
  private var statistics = Statistics()
  /// The file that `writeStatistics()` writes, or nil to only print the
  /// statistics.
  private let statisticsPath: String?

  /// Creates a context that writes its statistics to a file of its own in
  /// `statisticsDirectory`, if it is not nil.
  init(maxLength: Int, statisticsDirectory: String? = nil) {
    self.maxLength = maxLength
    self.statisticsPath = statisticsDirectory.map {
      try? FileManager.default.createDirectory(
        atPath: $0, withIntermediateDirectories: true
      )
      return Self.statisticsPath(in: $0)
    }
  }

  func getOrCreateInput(from text: String) -> FuzzerInput {
    for idx in cachedInputs.indices where cachedInputs[idx].originalText == text {
      for i in (0 ..< idx).reversed() {
        cachedInputs.swapAt(i, i + 1)
      }
      return cachedInputs.first!
    }
    let cached = FuzzerInput(from: text)
    cachedInputs.insert(cached, at: 0)
    if cachedInputs.count > Self.maxInputs {
      cachedInputs.removeSubrange(Self.maxInputs...)
    }
    return cached
  }

  func mutating(_ text: String, seed: UInt32) -> String {
    getOrCreateInput(from: text).mutated(seed: seed, maxLength: maxLength)
  }

  func crossingOver(_ text: String, with donorText: String, seed: UInt32) -> String {
    let donor = getOrCreateInput(from: donorText)
    return getOrCreateInput(from: text).crossedOver(
      with: donor, seed: seed, maxLength: maxLength
    )
  }

  /// Copies `text` into a buffer from `malloc`, which the caller frees.
  static func export(
    _ text: String,
    to out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    length outLen: UnsafeMutablePointer<Int>
  ) {
    var text = text
    text.withUTF8 { buffer in
      let ptr = malloc(buffer.count).assumingMemoryBound(to: CChar.self)
      memcpy(ptr, buffer.baseAddress!, buffer.count)
      out.pointee = ptr
      outLen.pointee = buffer.count
    }
  }
}

// MARK: - Statistics

extension FuzzingContext {
  /// How the harness's compile of an input ended. The raw values match
  /// `JobOutcome` in swift-fuzzer.cpp; a later case is worse.
  enum JobOutcome: Int, CaseIterable {
    case clean = 0
    case hadErrors = 1
    case invalidArgs = 2
    case setupFailed = 3

    var label: String {
      switch self {
      case .clean: "no errors"
      case .hadErrors: "with errors"
      case .invalidArgs: "rejected arguments"
      case .setupFailed: "setup failed"
      }
    }
  }

  /// Counts of the inputs that the harness compiled.
  struct Statistics {
    var outcomes: [JobOutcome: Int] = [:]

    /// The number of inputs that compiled with each setting and feature, by
    /// `CompilerArgs.units`.
    var argumentCounts: [String: Int] = [:]
  }

  func recordCompile(of input: FuzzerInput, outcome: JobOutcome) {
    statistics.outcomes[outcome, default: 0] += 1
    for unit in input.args.units {
      statistics.argumentCounts[unit, default: 0] += 1
    }
    // A crash ends the process without running exit handlers, so the file is
    // kept up to date during the run.
    if statistics.outcomes.values.reduce(0, +) % Self.statisticsWriteInterval == 0 {
      writeStatistics()
    }
  }

  /// The statistics as text, or nil before the first compile.
  var statisticsReport: String? {
    statistics.report
  }

  /// The number of compiles after which `recordCompile` rewrites the
  /// statistics file.
  static let statisticsWriteInterval = 100

  /// Replaces the statistics file's contents with `statisticsReport`. Does
  /// nothing without a statistics directory or before the first compile.
  func writeStatistics() {
    guard let statisticsPath, let report = statisticsReport else {
      return
    }
    try? report.write(toFile: statisticsPath, atomically: true, encoding: .utf8)
  }

  /// A path in `directory` that no other fuzzing process uses. Fork mode runs
  /// many short jobs, so a process ID alone can repeat during a long run.
  private static func statisticsPath(in directory: String) -> String {
    let milliseconds = UInt64(Date().timeIntervalSince1970 * 1000)
    return "\(directory)/swift-fuzzer-stats-\(getpid())-\(milliseconds).txt"
  }
}

extension FuzzingContext.Statistics {
  var report: String? {
    let total = outcomes.values.reduce(0, +)
    guard total > 0 else {
      return nil
    }
    func line(_ label: String, _ count: Int) -> String {
      "  \(label): \(count) (\(String(format: "%.1f", 100 * Double(count) / Double(total)))%)"
    }
    var lines = ["swift-fuzzer statistics for \(total) inputs:"]
    for outcome in FuzzingContext.JobOutcome.allCases {
      lines.append(line(outcome.label, outcomes[outcome, default: 0]))
    }
    lines.append("argument rates:")
    let sortedCounts = argumentCounts.sorted {
      $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
    }
    for (unit, count) in sortedCounts {
      lines.append(line(unit, count))
    }
    return lines.joined(separator: "\n") + "\n"
  }
}

struct SourceKitRequest: Codable, Hashable {
  enum Kind: String, Codable {
    case complete, cursorInfo

    init?(index: Int) {
      let result: Self? = switch index {
      case 0:
          .complete
      case 1:
          .cursorInfo
      default: nil
      }
      guard let result else { return nil }
      self = result
    }

    var index: Int {
      switch self {
      case .complete:
        0
      case .cursorInfo:
        1
      }
    }
  }
  var kind: Kind
  var offset: Int
  var fileIdx: Int
}

let defaultJSONEncoder = {
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  return encoder
}()

struct FuzzHeader: Codable {
  var splits: [Int] = []
  var sourceKitRequests: [SourceKitRequest] = []
  var extraArgs: [String] = []
  /// The arguments that every mutant keeps; the mutator draws the rest. nil
  /// for an input that no mutation produced, whose `extraArgs` give them.
  var baseArgs: [String]?
  /// Whether to compile each buffer in its own frontend job with
  /// `-primary-file`, instead of one whole-module job.
  var primaryFileJobs = false
  var extraOpts: [String: Any] = [:]

  init() {}

  init?(from str: some StringProtocol) {
    guard let result = try? JSONDecoder().decode(
      FuzzHeader.self, from: Data(str.utf8)
    ) else {
      return nil
    }
    self = result
  }

  struct CodingKeys: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
      self.stringValue = stringValue
    }
    init?(intValue: Int) {
      return nil
    }

    init(_ str: String) {
      self.stringValue = str
    }

    static let splits = Self("splits")
    static let sourceKitRequests = Self("sourceKitRequests")
    static let extraArgs = Self("extraArgs")
    static let baseArgs = Self("baseArgs")
    static let primaryFileJobs = Self("primaryFileJobs")
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.splits = try container.decodeIfPresent([Int].self, forKey: .splits) ?? []
    self.sourceKitRequests = try container.decodeIfPresent([SourceKitRequest].self, forKey: .sourceKitRequests) ?? []
    self.extraArgs = try container.decodeIfPresent([String].self, forKey: .extraArgs) ?? []
    self.baseArgs = try container.decodeIfPresent([String].self, forKey: .baseArgs)
    self.primaryFileJobs = try container.decodeIfPresent(Bool.self, forKey: .primaryFileJobs) ?? false
    let knownKeys: Set<CodingKeys> = [.splits, .sourceKitRequests, .extraArgs, .baseArgs, .primaryFileJobs]
    for extraKey in container.allKeys where !knownKeys.contains(extraKey) {
      if let str = try? container.decode(String.self, forKey: extraKey) {
        extraOpts[extraKey.stringValue] = str
      } else if let dict = try? container.decode([String:String].self, forKey: extraKey) {
        extraOpts[extraKey.stringValue] = dict
      }
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(splits, forKey: .splits)
    try container.encode(sourceKitRequests, forKey: .sourceKitRequests)
    try container.encode(extraArgs, forKey: .extraArgs)
    try container.encodeIfPresent(baseArgs, forKey: .baseArgs)
    try container.encode(primaryFileJobs, forKey: .primaryFileJobs)
    for (key, value) in extraOpts {
      if let str = value as? String {
        try container.encode(str, forKey: CodingKeys(key))
      } else if let dict = value as? [String: String] {
        try container.encode(dict, forKey: CodingKeys(key))
      }
    }
  }

  var asTrivia: Trivia {
    [
      .lineComment(
        "// " + String(
          decoding: try! defaultJSONEncoder.encode(self), as: UTF8.self
        )
      ),
      .newlines(1)
    ]
  }
}

final class FuzzerInput {
  let header: FuzzHeader
  let headerOffset: Int
  let trees: [SourceFileSyntax]
  let originalText: String
  /// The arguments that this input compiles with.
  let args: CompilerArgs
  /// The arguments that every mutant of this input keeps.
  let baseArgs: CompilerArgs
  /// `args.jobArguments` as C strings, for the harness's compile jobs.
  let extraArgs: CArguments
  /// The arguments of a SourceKit request, as C strings.
  let sourceKitRequestArgs: CArguments

  init(from text: String) {
    let (header, body) = Self.takeFuzzHeader(text)
    // The input compiles with its parsed arguments rather than its header's,
    // so that no input runs with an argument that the parse drops.
    let args = CompilerArgs(parsing: header.extraArgs)
    self.header = header
    self.args = args
    self.baseArgs = header.baseArgs.map { CompilerArgs(parsing: $0) } ?? args
    self.trees = Self.parse(body, splits: header.splits, args: args)
    self.headerOffset = text.utf8.count - body.utf8.count
    self.originalText = text
    self.extraArgs = CArguments(args.jobArguments)
    self.sourceKitRequestArgs = CArguments(args.sourceKitRequestArguments)
  }
}

extension FuzzerInput {
  /// Arguments as C strings, which the harness reads while the owner lives.
  struct CArguments: ~Copyable {
    let pointers: UnsafeMutableBufferPointer<UnsafeMutablePointer<CChar>>

    init(_ arguments: [String]) {
      pointers = .allocate(capacity: arguments.count)
      for (idx, arg) in arguments.enumerated() {
        pointers.initializeElement(at: idx, to: arg.withCString { strdup($0) })
      }
    }

    deinit {
      for arg in pointers {
        free(arg)
      }
      pointers.deallocate()
    }
  }
}

extension FuzzerInput {
  private static func takeFuzzHeader(_ text: String) -> (FuzzHeader, String) {
    guard text.hasPrefix("// {"), let newline = text.firstIndex(of: "\n"),
          let header = FuzzHeader(from: text.dropFirst(3)[..<newline]) else {
      return (FuzzHeader(), text)
    }
    return (header, String(text[text.index(after: newline)...]))
  }

  private static func getBufferSegments(
    _ splits: [Int], range: Range<Int>
  ) -> [Range<Int>] {
    let splitOffsets = [range.lowerBound] + splits.map { $0 + range.lowerBound } + [range.upperBound]
    return zip(splitOffsets, splitOffsets.dropFirst()).map { $0 ..< $1 }
  }

  var bufferSegments: [Range<Int>] {
    Self.getBufferSegments(
      header.splits, range: headerOffset ..< originalText.utf8.count
    )
  }

  private static func parse(
    _ text: String, splits: [Int], args: CompilerArgs
  ) -> [SourceFileSyntax] {
    var subtrees: [Substring] = []
    let textUTF8 = text.utf8
    for range in getBufferSegments(splits, range: 0 ..< textUTF8.count) {
      // Would be quadratic if splits were proportional to length, but that's
      // currently not the case.
      let start = textUTF8.index(textUTF8.startIndex, offsetBy: range.lowerBound)
      let end = textUTF8.index(textUTF8.startIndex, offsetBy: range.upperBound)
      subtrees.append(text[start ..< end])
    }
    return subtrees.map { args.parse(String($0)) }
  }

  private static func getTokenOffsets(_ tree: SourceFileSyntax) -> [Int] {
    var seenOffsets: Set<Int> = []
    var offsets: [Int] = []
    for token in tree.tokens(viewMode: .sourceAccurate)
    where token.tokenKind != .endOfFile {
      let start = token.positionAfterSkippingLeadingTrivia.utf8Offset
      let end = token.endPositionBeforeTrailingTrivia.utf8Offset
      for offset in [start, end] where seenOffsets.insert(offset).inserted {
        offsets.append(offset)
      }
    }
    return offsets
  }

  private static func getSourceKitRequests(
    offsets: [[Int]], using random: inout some RandomNumberGenerator
  ) -> [SourceKitRequest] {
    let joinedOffsets = offsets.flatMap {$0}
    if joinedOffsets.isEmpty {
      return []
    }
    // Aim to do an average of 1 request per 100 offsets, 10 reqs max.
    let tokenMul = 100
    let maxReqs = 10
    let precisionMul = 1_000_000
    let averageMul = max(tokenMul, joinedOffsets.count)
    let probMul = (precisionMul * (averageMul - tokenMul)) / averageMul

    // A mutation can leave a buffer empty, with no offset to pick.
    let fileIdxs = offsets.indices.filter { !offsets[$0].isEmpty }
    var selected: Set<SourceKitRequest> = []
    repeat {
      while selected.count < joinedOffsets.count {
        let fileIdx = fileIdxs.randomElement(using: &random)!
        let newOffset = offsets[fileIdx].randomElement(using: &random)!
        let req = SourceKitRequest(
          kind: .complete, offset: newOffset, fileIdx: fileIdx
        )
        if selected.insert(req).inserted { break }
      }
    } while selected.count < maxReqs &&
              Int.random(in: 0 ..< precisionMul, using: &random) < probMul

    return selected.sorted(by: { ($0.fileIdx, $0.offset) < ($1.fileIdx, $1.offset) })
  }
}

// MARK: - Mutation

extension FuzzerInput {
  /// A mutant of this input with about `maxLength` bytes at most. The same
  /// input, `seed`, and `maxLength` give the same mutant.
  func mutated(seed: UInt32, maxLength: Int) -> String {
    var random = SyntaxMutator.SeededGenerator(seed: UInt64(seed))
    var buffers = Self.strippingLeadingTrivia(trees)
    var base = baseArgs

    // 1% split or join files, 10% only draw new arguments, and the rest mutate
    // code. A mutant with the same code runs a clean input under new
    // arguments, while a code mutation often adds a type-checking error, after
    // which SIL and IR options have no effect.
    let roll = Int.random(in: 0 ..< 100, using: &random)
    if roll == 0 {
      buffers = Self.splittingOrJoining(buffers, args: args, using: &random)
    }
    // Draw the arguments first, so the mutant is valid in their language mode
    // and features.
    let newArgs = drawArgs(for: buffers, using: &random)
    if roll > 10 {
      let bufferIdx = Int.random(in: buffers.indices, using: &random)
      let mutator = SyntaxMutator(
        configuration: newArgs.mutatorConfiguration(forBuffer: bufferIdx)
      )
      buffers[bufferIdx] = mutator.mutate(
        buffers[bufferIdx],
        maxOutputBytes: maxBufferLength(bufferIdx, maxLength: maxLength),
        using: &random
      ).tree
      base = base.keepingParserFeatures(of: newArgs, neededBy: buffers[bufferIdx])
    }
    return Self.encode(
      buffers, header: header, baseArgs: base, args: newArgs, using: &random
    )
  }

  /// A mutant of this input that splices code from a buffer of `donor` into
  /// one of its buffers, with about `maxLength` bytes at most. The same inputs,
  /// `seed`, and `maxLength` give the same mutant.
  func crossedOver(
    with donor: FuzzerInput, seed: UInt32, maxLength: Int
  ) -> String {
    var random = SyntaxMutator.SeededGenerator(seed: UInt64(seed))
    var buffers = Self.strippingLeadingTrivia(trees)

    let newArgs = drawArgs(for: buffers, using: &random)
    let bufferIdx = Int.random(in: buffers.indices, using: &random)
    let donorTree = donor.trees[Int.random(in: donor.trees.indices, using: &random)]
    let mutator = SyntaxMutator(
      configuration: newArgs.mutatorConfiguration(forBuffer: bufferIdx)
    )
    buffers[bufferIdx] = mutator.crossOver(
      buffers[bufferIdx],
      donor: donorTree,
      maxOutputBytes: maxBufferLength(bufferIdx, maxLength: maxLength),
      using: &random
    ).tree
    let base = baseArgs.keepingParserFeatures(
      of: newArgs, neededBy: buffers[bufferIdx]
    )
    return Self.encode(
      buffers, header: header, baseArgs: base, args: newArgs, using: &random
    )
  }

  /// The arguments of a mutant with `buffers`: `baseArgs`, plus a draw from
  /// the standard menu without the drawn features that would give one of
  /// `buffers` parse errors.
  private func drawArgs(
    for buffers: [SourceFileSyntax],
    using random: inout some RandomNumberGenerator
  ) -> CompilerArgs {
    baseArgs.drawing(
      context: .init(bufferCount: buffers.count), using: &random
    ).droppingParserFeatures(notIn: baseArgs, thatBreak: buffers)
  }

  /// The size of the buffer at `bufferIdx` that keeps this input at
  /// `maxLength` bytes, if the header keeps its current size.
  private func maxBufferLength(_ bufferIdx: Int, maxLength: Int) -> Int {
    let otherBytes = originalText.utf8.count - bufferSegments[bufferIdx].count
    return max(0, maxLength - otherBytes)
  }

  /// Strips leading trivia from the first token in the first tree. This
  /// ensures we get rid of uninteresting trivia that is usually written at the
  /// top of fuzz inputs, e.g RUN lines.
  private static func strippingLeadingTrivia(
    _ trees: [SourceFileSyntax]
  ) -> [SourceFileSyntax] {
    var trees = trees
    trees[0].leadingTrivia = []
    return trees
  }

  /// The text of a buffer. It ends in a newline, so joining it with the next
  /// buffer cannot merge two tokens.
  private static func bufferText(_ tree: SourceFileSyntax) -> String {
    let text = tree.description
    return text.utf8.last == UInt8(ascii: "\n") ? text : text + "\n"
  }

  /// The input that holds `buffers` and compiles with `args`, with new splits
  /// and SourceKit requests in `header`.
  private static func encode(
    _ buffers: [SourceFileSyntax], header: FuzzHeader,
    baseArgs: CompilerArgs, args: CompilerArgs,
    using random: inout some RandomNumberGenerator
  ) -> String {
    var header = header
    header.baseArgs = baseArgs.arguments
    header.extraArgs = args.arguments
    // A mutation can give the first token leading trivia again.
    let buffers = strippingLeadingTrivia(buffers)
    let texts = buffers.map(bufferText)

    header.splits = []
    var splitOffset = 0
    for text in texts.dropLast() {
      splitOffset += text.utf8.count
      header.splits.append(splitOffset)
    }
    header.sourceKitRequests = getSourceKitRequests(
      offsets: buffers.map(getTokenOffsets), using: &random
    )
    // Always use primary-file jobs for multi-file compile jobs, they find the
    // most interesting cases.
    header.primaryFileJobs = args.usesPrimaryFileJobs(bufferCount: buffers.count)

    var result = ""
    header.asTrivia.write(to: &result)
    for text in texts {
      result += text
    }
    return result
  }
}

// MARK: - Splitting and joining

extension FuzzerInput {
  /// Splits a single buffer in two, or joins multiple buffers into one, which
  /// parse with `args`. Returns `buffers` when a split would give a buffer
  /// parse errors.
  private static func splittingOrJoining(
    _ buffers: [SourceFileSyntax], args: CompilerArgs,
    using random: inout some RandomNumberGenerator
  ) -> [SourceFileSyntax] {
    guard buffers.count == 1 else {
      let joined = buffers.map(bufferText).joined()
      return [args.parse(joined)]
    }
    let file = buffers[0]
    let items = Array(file.statements)
    guard !items.contains(where: isFilePrivate) else {
      // Code that moves to the new buffer could no longer see a private
      // declaration that stays, or the other way around.
      return buffers
    }

    // Only a trailing run of declarations can move to the new buffer.
    var firstMovableIdx = items.endIndex
    while firstMovableIdx > items.startIndex,
          canMoveToLibraryFile(
            items[firstMovableIdx - 1], parsesAsLibrary: args.parsesAsLibrary
          ) {
      firstMovableIdx -= 1
    }
    let lowestSplitIdx = max(firstMovableIdx, 1)
    guard lowestSplitIdx < items.endIndex else {
      return buffers
    }
    let splitIdx = Int.random(
      in: lowestSplitIdx ..< items.endIndex, using: &random
    )

    // The new buffer needs the imports that the moved code may rely on.
    let imports = items[..<splitIdx].filter { $0.item.is(ImportDeclSyntax.self) }
    let kept = file.with(\.statements, CodeBlockItemListSyntax(items[..<splitIdx]))
    let moved = SourceFileSyntax(
      statements: CodeBlockItemListSyntax(imports + items[splitIdx...])
    )
    // Parse the text, so the new trees have correct positions. A moved item
    // that followed a ';' on the same line has no newline before it.
    let split = [kept, moved].map { args.parse(bufferText($0)) }
    return split.contains(where: \.hasError) ? buffers : split
  }

  /// Whether `item` is a `private` or `fileprivate` declaration.
  private static func isFilePrivate(_ item: CodeBlockItemSyntax) -> Bool {
    guard let modifiers = item.item.asProtocol((any WithModifiersSyntax).self)?.modifiers else {
      return false
    }
    return modifiers.contains {
      $0.name.tokenKind == .keyword(.private) ||
        $0.name.tokenKind == .keyword(.fileprivate)
    }
  }

  /// Whether `item` stays valid when it moves from buffer 0 to a library file.
  private static func canMoveToLibraryFile(
    _ item: CodeBlockItemSyntax, parsesAsLibrary: Bool
  ) -> Bool {
    switch item.item.kind {
    case .actorDecl, .classDecl, .enumDecl, .extensionDecl, .functionDecl,
        .operatorDecl, .precedenceGroupDecl, .protocolDecl, .structDecl,
        .typeAliasDecl:
      return true
    case .variableDecl:
      // A variable in a main file is top-level code, which a library file
      // cannot hold, and which has different isolation in Swift 6.
      return parsesAsLibrary
    default:
      return false
    }
  }
}

// MARK: - C entry points

@_cdecl("swift_Fuzzing_getFuzzerInput")
public func getFuzzerInput(
  _ inputPtr: UnsafePointer<CChar>, _ inputCount: Int,
  _ rawContext: UnsafeMutableRawPointer
) -> UnsafeMutableRawPointer {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let inputBuffer = UnsafeRawBufferPointer(start: inputPtr, count: inputCount)
  let input = context.getOrCreateInput(from: String(decoding: inputBuffer, as: UTF8.self))
  // We can pass unretained since it's cached in the context, in principle it
  // could be evicted but that only ought to happen across inputs, which it
  // shouldn't be persisted across.
  return Unmanaged.passUnretained(input).toOpaque()
}

@_cdecl("swift_Fuzzing_getNumBuffers")
public func swift_Fuzzing_getNumBuffers(
  _ rawInput: UnsafeMutableRawPointer
) -> Int {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  return input.trees.count
}

@_cdecl("swift_Fuzzing_getBuffer")
public func swift_Fuzzing_getBuffer(
  _ rawInput: UnsafeMutableRawPointer, _ inputPtr: UnsafePointer<CChar>,
  _ index: Int, _ outLen: UnsafeMutablePointer<Int>
) -> UnsafePointer<CChar> {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  let r = input.bufferSegments[index]
  outLen.pointee = r.upperBound - r.lowerBound
  return inputPtr + r.lowerBound
}

@_cdecl("swift_Fuzzing_getNumSourceKitRequests")
public func swift_Fuzzing_getNumSourceKitRequests(
  _ rawInput: UnsafeMutableRawPointer
) -> Int {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  return input.header.sourceKitRequests.count
}

@_cdecl("swift_Fuzzing_getSourceKitRequest")
public func swift_Fuzzing_getSourceKitRequest(
  _ rawInput: UnsafeMutableRawPointer, _ index: Int,
  _ outKind: UnsafeMutablePointer<Int>, _ outOffset: UnsafeMutablePointer<Int>,
  _ outBufferIdx: UnsafeMutablePointer<Int>
) {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  let req = input.header.sourceKitRequests[index]
  outKind.pointee = req.kind.index
  outOffset.pointee = req.offset
  outBufferIdx.pointee = req.fileIdx
}

@_cdecl("swift_Fuzzing_getPrimaryFileJobs")
public func swift_Fuzzing_getPrimaryFileJobs(
  _ rawInput: UnsafeMutableRawPointer
) -> Bool {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  return input.header.primaryFileJobs
}

@_cdecl("swift_Fuzzing_getExtraArgs")
public func swift_Fuzzing_getExtraArgs(
  _ rawInput: UnsafeMutableRawPointer, _ outCount: UnsafeMutablePointer<Int>
) -> UnsafePointer<UnsafeMutablePointer<CChar>> {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  outCount.pointee = input.extraArgs.pointers.count
  return .init(input.extraArgs.pointers.baseAddress!)
}

/// The arguments that the harness adds for SourceKit requests, in place of
/// the extra arguments.
@_cdecl("swift_Fuzzing_getSourceKitRequestArgs")
public func swift_Fuzzing_getSourceKitRequestArgs(
  _ rawInput: UnsafeMutableRawPointer, _ outCount: UnsafeMutablePointer<Int>
) -> UnsafePointer<UnsafeMutablePointer<CChar>> {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  outCount.pointee = input.sourceKitRequestArgs.pointers.count
  return .init(input.sourceKitRequestArgs.pointers.baseAddress!)
}

@_cdecl("swift_Fuzzing_createFuzzingContext")
public func swift_Fuzzing_createFuzzingContext(
  _ maxLength: Int
) -> UnsafeMutableRawPointer {
  // Fork mode deletes each job's log, so the statistics that the harness
  // prints at exit are lost unless they also go to a file.
  let statisticsDirectory = ProcessInfo.processInfo.environment["SWIFT_FUZZER_STATS_DIR"]
  let context = FuzzingContext(
    maxLength: maxLength, statisticsDirectory: statisticsDirectory
  )
  return Unmanaged.passRetained(context).toOpaque()
}

@_cdecl("swift_Fuzzing_recordCompile")
public func swift_Fuzzing_recordCompile(
  _ rawContext: UnsafeMutableRawPointer, _ rawInput: UnsafeMutableRawPointer,
  _ rawOutcome: Int
) {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  guard let outcome = FuzzingContext.JobOutcome(rawValue: rawOutcome) else {
    return
  }
  context.recordCompile(of: input, outcome: outcome)
}

/// Prints the statistics to stderr, and writes them to the statistics file if
/// `SWIFT_FUZZER_STATS_DIR` was set.
@_cdecl("swift_Fuzzing_printStatistics")
public func swift_Fuzzing_printStatistics(
  _ rawContext: UnsafeMutableRawPointer
) {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  if let report = context.statisticsReport {
    FileHandle.standardError.write(Data(report.utf8))
  }
  context.writeStatistics()
}

@_cdecl("swift_Fuzzing_mutateSyntax")
public func swift_Fuzzing_mutateSyntax(
  _ inputPtr: UnsafePointer<CChar>, _ inputCount: Int,
  _ rawContext: UnsafeMutableRawPointer, _ seed: UInt32,
  _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
  _ outLen: UnsafeMutablePointer<Int>
) {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let buffer = UnsafeRawBufferPointer(start: inputPtr, count: inputCount)
  let mutant = context.mutating(
    String(decoding: buffer, as: UTF8.self), seed: seed
  )
  FuzzingContext.export(mutant, to: out, length: outLen)
}

@_cdecl("swift_Fuzzing_crossOver")
public func swift_Fuzzing_crossOver(
  _ inputPtr: UnsafePointer<CChar>, _ inputCount: Int,
  _ donorPtr: UnsafePointer<CChar>, _ donorCount: Int,
  _ rawContext: UnsafeMutableRawPointer, _ seed: UInt32,
  _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
  _ outLen: UnsafeMutablePointer<Int>
) {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let buffer = UnsafeRawBufferPointer(start: inputPtr, count: inputCount)
  let donorBuffer = UnsafeRawBufferPointer(start: donorPtr, count: donorCount)
  let mutant = context.crossingOver(
    String(decoding: buffer, as: UTF8.self),
    with: String(decoding: donorBuffer, as: UTF8.self),
    seed: seed
  )
  FuzzingContext.export(mutant, to: out, length: outLen)
}
