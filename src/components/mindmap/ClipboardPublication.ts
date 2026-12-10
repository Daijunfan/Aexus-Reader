export interface ClipboardPublicationTicket {
  /** True only while this operation is pending and no newer write intent exists. */
  current(): boolean;
  /** Await earlier publications before producing browser data or invoking a native write. */
  waitForTurn(): Promise<void>;
}

let writeIntent: symbol | null = null;
let publications: Promise<void> = Promise.resolve();
let invokingOperation = false;

/**
 * Reserve an ordered publication and enter its callback synchronously, preserving
 * browser user activation. The callback owns preparation, the actual write and
 * any confirmed-write follow-up. It must not start another publication or await
 * the global drain; use its ticket's preceding turn instead.
 */
export function runClipboardPublication<T>(
  operation: (ticket: ClipboardPublicationTicket) => Promise<T> | T,
): Promise<T> {
  if (invokingOperation) throw new Error("A clipboard publication cannot synchronously start another publication");
  const previous = publications, intent = Symbol("clipboard-write");
  writeIntent = intent;
  let active = true, release: () => void = () => {};
  const completed = new Promise<void>(resolve => { release = resolve; });
  // Reserve before entering user code. Early browser rejection cannot drop an
  // older native write from the queue or let a later publication overtake it.
  publications = Promise.allSettled([previous, completed]).then(() => {});
  const ticket: ClipboardPublicationTicket = {
    current: () => active && writeIntent === intent,
    waitForTurn: () => previous,
  };
  const finish = () => { active = false; release(); };
  try {
    invokingOperation = true;
    const result = Promise.resolve(operation(ticket));
    void result.then(finish, finish);
    return result;
  } catch (reason) {
    finish();
    return Promise.reject(reason);
  } finally {
    invokingOperation = false;
  }
}

/** Wait for writes already reserved at this call. This does not create a new write intent. */
export function waitForClipboardPublications(): Promise<void> {
  return publications;
}
