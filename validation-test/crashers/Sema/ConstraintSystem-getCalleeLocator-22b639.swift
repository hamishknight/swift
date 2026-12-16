// {"kind":"typecheck","original":"da0015e9","signature":"swift::constraints::ConstraintSystem::getCalleeLocator(swift::constraints::ConstraintLocator*, bool, llvm::function_ref<swift::Type (swift::Expr*)>, llvm::function_ref<swift::Type (swift::Type)>, llvm::function_ref<std::__1::optional<swift::constraints::SelectedOverload> (swift::constraints::ConstraintLocator*)>)","signatureAssert":"Assertion failed: (!fnTy->is<TypeVariableType>()), function operator()","signatureNext":"ConstraintSystem::matchFunctionResultTypes"}
// RUN: not --crash %target-swift-frontend -typecheck %s
func a<each b>(c: repeat each b
func
  a( SuspendingClock)
  -> ()
  -> Int
a(each c)(
