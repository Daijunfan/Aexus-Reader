import assert from "node:assert/strict";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import test from "node:test";
import { buildSync } from "esbuild";

const root = dirname(import.meta.dirname);
const libDir = join(root, "src/components/library");

function loadTrashModule() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export { moveEntriesToTrash } from './libraryTrashAction';
        export { api } from '../../api/tauri';
      `,
      resolveDir: libDir,
      loader: "ts",
    },
    platform: "node",
    format: "cjs",
    packages: "external",
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  new Function("require", "module", outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const { moveEntriesToTrash, api } = loadTrashModule();

test("moveEntriesToTrash partial failure refreshes library, clears selection, rethrows error, and suppresses success toast", async () => {
  const origDeleteDoc = api.deleteDocument;
  const origDeleteStudy = api.deleteStudySet;
  try {
    const boom = new Error("disk locked");
    api.deleteDocument = async id => {
      if (id === "doc-1") return;
      throw boom;
    };
    api.deleteStudySet = async () => {
      throw boom;
    };

    let refreshCount = 0;
    let clearCount = 0;
    const toasts = [];
    const entries = [
      { kind: "document", id: "doc-1" },
      { kind: "study", id: "study-2" },
    ];

    await assert.rejects(
      () => moveEntriesToTrash(entries, {
        refreshLibrary: async () => { refreshCount += 1; },
        clearSelection: () => { clearCount += 1; },
        showToast: msg => { toasts.push(msg); },
        t: (_zh, en) => en,
      }),
      err => err === boom,
    );

    assert.equal(refreshCount, 1, "refreshLibrary must run once after partial deletion");
    assert.equal(clearCount, 1, "clearSelection must run once after partial deletion");
    assert.deepEqual(toasts, [], "showToast must NOT be called when batch trash fails partway");
  } finally {
    api.deleteDocument = origDeleteDoc;
    api.deleteStudySet = origDeleteStudy;
  }
});

test("moveEntriesToTrash full success refreshes library, clears selection, and shows toast", async () => {
  const origDeleteDoc = api.deleteDocument;
  const origDeleteStudy = api.deleteStudySet;
  try {
    const deleted = [];
    api.deleteDocument = async (id, permanent) => { deleted.push(["document", id, permanent]); };
    api.deleteStudySet = async (id, permanent) => { deleted.push(["study", id, permanent]); };

    let refreshCount = 0;
    let clearCount = 0;
    const toasts = [];
    const entries = [
      { kind: "document", id: "doc-1" },
      { kind: "study", id: "study-2" },
    ];

    const moved = await moveEntriesToTrash(entries, {
      refreshLibrary: async () => { refreshCount += 1; },
      clearSelection: () => { clearCount += 1; },
      showToast: msg => { toasts.push(msg); },
      t: (_zh, en) => en,
    });

    assert.equal(moved, 2);
    assert.deepEqual(deleted, [["document", "doc-1", false], ["study", "study-2", false]]);
    assert.equal(refreshCount, 1);
    assert.equal(clearCount, 1);
    assert.deepEqual(toasts, ["Moved 2 items to Trash"]);
  } finally {
    api.deleteDocument = origDeleteDoc;
    api.deleteStudySet = origDeleteStudy;
  }
});
