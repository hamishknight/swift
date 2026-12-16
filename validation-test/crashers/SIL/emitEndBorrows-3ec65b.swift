// {"extraArgs":["-enable-sil-opaque-values"],"kind":"emit-sil","original":"501ee80d","signature":"emitEndBorrows(swift::SILValue, (anonymous namespace)::AddressLoweringState&)","signatureAssert":"Assertion failed: (!use->isLifetimeEnding() || isa<EndBorrowInst>(use->getUser())), function emitEndBorrows","signatureNext":"UseRewriter::emitExtract"}
// RUN: not --crash %target-swift-frontend -emit-sil -o /dev/null -enable-sil-opaque-values %s
struct a<b>: ~Copyable {
  var c: b {
    _read {
    }
  }
}
struct d<e: ~Copyable, f>: ~Copyable {
  var j: e
  var g: f
  func h<i>() where e == a<i> {
    j.c
  }
}
