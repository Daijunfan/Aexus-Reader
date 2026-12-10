/** Hidden WebKit windows may suspend the animation clock. Captures must use
 * the same final state the live UI reaches after its finite CSS transitions. */
export function settleSnapshotTransitions() {
  for(const animation of document.getAnimations()) {
    if(animation instanceof CSSTransition&&(animation.playState==="running"||animation.pending))animation.finish();
  }
}
