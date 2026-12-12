import { Component, createRef, type ReactElement, type ReactNode } from "react";

type PaperProps = {
  cardID: string;
  back: boolean;
  flip: boolean;
  children: ReactElement;
  scratch?: ReactNode;
};

// Reuse the outgoing keyed face for the duration of the turn. The new face and
// its controls are live immediately, including when another key interrupts it.
export class ReviewPaper extends Component<PaperProps> {
  private host = createRef<HTMLDivElement>();
  private outgoing?: HTMLElement;

  getSnapshotBeforeUpdate(previous: PaperProps) {
    const host = this.host.current!;
    if (previous.children.key === this.props.children.key || host.closest('[data-headless="true"]') ||
        document.hidden || matchMedia("(prefers-reduced-motion: reduce)").matches) return null;
    return host.firstElementChild as HTMLElement;
  }

  componentDidUpdate(previous: PaperProps, _: unknown, old: HTMLElement | null) {
    if (previous.children.key === this.props.children.key) return;
    this.outgoing?.remove();
    if (!old) return;
    const host = this.host.current!, face = host.firstElementChild as HTMLElement;
    this.outgoing = old;
    old.inert = true;
    old.setAttribute("aria-hidden", "true");
    old.classList.replace("rv-paper", "rv-outgoing");
    host.append(old);

    let exit: Animation;
    if (previous.cardID !== this.props.cardID) {
      const timing = { duration: 340, easing: "cubic-bezier(.22,.8,.25,1)" };
      exit = old.animate([{transform:"translateX(0)",opacity:1},{transform:"translateX(-100%)",opacity:0}], timing);
      face.animate([{transform:"translateX(100%)",opacity:0},{transform:"translateX(0)",opacity:1}], timing);
    } else if (this.props.flip) {
      const timing = { duration: 380, easing: "cubic-bezier(.32,0,.22,1)" };
      const sign = this.props.back ? 1 : -1;
      const frames = (start:number) => [0, 90, 180].map(angle => ({
        transform: `rotateY(${(start + angle) * sign}deg) scale(${angle === 90 ? .88 : 1})`,
        filter: angle === 90 ? "brightness(.88)" : "brightness(1)",
        boxShadow: angle === 90 ? "0 14px 28px var(--rv-shadow-peak)" : "0 2px 10px var(--rv-shadow-rest)",
      }));
      exit = old.animate(frames(0), timing);
      face.animate(frames(-180), timing);
    } else {
      exit = old.animate({ opacity: [1,0] }, 140);
    }
    exit.onfinish = () => {
      old.remove();
      if (this.outgoing === old) this.outgoing = undefined;
    };
  }

  render() {
    return <div className="rv-paper-stage" ref={this.host}>{this.props.children}{this.props.scratch}</div>;
  }
}
