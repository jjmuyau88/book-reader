import * as pdfjsLib from "./vendor/pdf.min.mjs";

pdfjsLib.GlobalWorkerOptions.workerSrc = "./vendor/pdf.worker.min.mjs";

// ============================================================
// Persistence (IndexedDB + localStorage Preferences)
// ============================================================

const DB_NAME = "BookReaderPWA";
const DB_VERSION = 1;

function openDB() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains("books")) {
        db.createObjectStore("books", { keyPath: "id" });
      }
      if (!db.objectStoreNames.contains("files")) {
        db.createObjectStore("files", { keyPath: "id" });
      }
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function dbGetAllBooks() {
  const db = await openDB();
  return new Promise((resolve, reject) => {
    const tx = db.transaction("books", "readonly");
    const req = tx.objectStore("books").getAll();
    req.onsuccess = () => {
      const list = req.result || [];
      list.sort((a, b) => (b.addedAt || 0) - (a.addedAt || 0));
      resolve(list);
    };
    req.onerror = () => reject(req.error);
  });
}

async function dbSaveBook(book, arrayBuffer = null) {
  const db = await openDB();
  return new Promise((resolve, reject) => {
    const stores = arrayBuffer ? ["books", "files"] : ["books"];
    const tx = db.transaction(stores, "readwrite");
    tx.objectStore("books").put(book);
    if (arrayBuffer) {
      tx.objectStore("files").put({ id: book.id, data: arrayBuffer });
    }
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
}

async function dbGetFileData(bookId) {
  const db = await openDB();
  return new Promise((resolve, reject) => {
    const tx = db.transaction("files", "readonly");
    const req = tx.objectStore("files").get(bookId);
    req.onsuccess = () => resolve(req.result ? req.result.data : null);
    req.onerror = () => reject(req.error);
  });
}

async function dbDeleteBook(bookId) {
  const db = await openDB();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(["books", "files"], "readwrite");
    tx.objectStore("books").delete(bookId);
    tx.objectStore("files").delete(bookId);
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
}

// ============================================================
// App State
// ============================================================

const ZOOM_STOPS = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0];
const ZOOM_PRESETS = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
const SPEED_PRESETS = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5];

const NOVELTY_VOICE_NAMES = new Set([
  "albert", "bad news", "bahh", "bells", "boing", "bubbles", "cellos",
  "deranged", "wobble", "fred", "good news", "hysterical", "jester",
  "junior", "kathy", "organ", "princess", "superstar", "ralph",
  "trinoids", "whisper", "zarvox", "eddy", "flo", "grandma",
  "grandpa", "reed", "rocko", "sandy", "shelley"
]);

function loadStoredFolders() {
  try {
    const raw = JSON.parse(localStorage.getItem("br.folders") || "[]");
    if (!Array.isArray(raw)) return [];
    return raw
      .filter((f) => f && typeof f.id === "string" && typeof f.name === "string" && f.name.trim())
      .map((f) => ({ id: f.id, name: f.name.trim(), createdAt: f.createdAt || Date.now() }))
      .sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
  } catch {
    return [];
  }
}

function saveStoredFolders(folders) {
  localStorage.setItem("br.folders", JSON.stringify(folders));
}

const state = {
  books: [],
  folders: loadStoredFolders(),
  selectedFolderFilter: "all", // "all" | "unfiled" | <folderId>
  movingBookId: null,
  selectedBookId: null,
  pdfDoc: null,
  pageCount: 0,
  currentPageIndex: 0, // 0-based
  zoomMode: "fit", // "fit" | "custom"
  scale: 1.0,
  theme: localStorage.getItem("br.theme") || "light",
  invertDarkPdf: localStorage.getItem("br.invertDarkPdf") !== "false",
  rate: clamp(parseFloat(localStorage.getItem("br.rate") || "1.0") || 1.0, 0.5, 2.5),
  voiceURI: localStorage.getItem("br.voiceURI") || null,
  voices: [],
  previewingVoiceURI: null,

  // Page rendering cache
  pageWrappers: [],
  pageRenderStates: new Map(), // pageIndex -> { scale, rendering }
  pageSentenceCache: new Map(), // pageIndex -> [Sentence]
  pageObserver: null,
  renderGeneration: 0,

  // Outline
  outlineItems: [],
  outlineSource: "embedded",
  extractingOutline: false,
  outlineToken: 0,

  // Speech state
  playbackState: "stopped", // "stopped" | "playing" | "paused"
  currentSentence: null,
  currentSentencePage: 0,
  currentSentenceIndex: 0,
  currentWordCharIndex: -1,
  currentWordLength: 0,
  speechGeneration: 0,
  queuedUtterances: new Set(),
  queueNextPage: 0,
  queueNextSentence: 0,
  queueFinishedBook: false,
  queueFilling: false,
  queueRefillRequested: false,
  isPickingStartPoint: false
};

// ============================================================
// DOM References
// ============================================================

const els = {
  sidebar: document.getElementById("sidebar"),
  sidebarBackdrop: document.getElementById("sidebarBackdrop"),
  toggleSidebarBtn: document.getElementById("toggleSidebarBtn"),
  closeSidebarBtn: document.getElementById("closeSidebarBtn"),
  pdfFileInput: document.getElementById("pdfFileInput"),
  manageFoldersBtn: document.getElementById("manageFoldersBtn"),
  librarySearchInput: document.getElementById("librarySearchInput"),
  folderFilterBar: document.getElementById("folderFilterBar"),
  bookList: document.getElementById("bookList"),
  bookTitleHeader: document.getElementById("bookTitleHeader"),
  readerToolbarControls: document.getElementById("readerToolbarControls"),
  emptyState: document.getElementById("emptyState"),
  pdfViewport: document.getElementById("pdfViewport"),
  pdfPagesContainer: document.getElementById("pdfPagesContainer"),
  speechBar: document.getElementById("speechBar"),

  // Toolbar
  zoomOutBtn: document.getElementById("zoomOutBtn"),
  zoomPillBtn: document.getElementById("zoomPillBtn"),
  zoomInBtn: document.getElementById("zoomInBtn"),
  pagePillBtn: document.getElementById("pagePillBtn"),
  bookmarkToggleBtn: document.getElementById("bookmarkToggleBtn"),
  contentsBtn: document.getElementById("contentsBtn"),
  themeBtn: document.getElementById("themeBtn"),

  // Pick start banner
  pickStartBanner: document.getElementById("pickStartBanner"),
  cancelPickStartBtn: document.getElementById("cancelPickStartBtn"),

  // Speech bar
  captionStrip: document.getElementById("captionStrip"),
  captionWave: document.getElementById("captionWave"),
  captionText: document.getElementById("captionText"),
  captionMeta: document.getElementById("captionMeta"),
  prevSentenceBtn: document.getElementById("prevSentenceBtn"),
  playPauseBtn: document.getElementById("playPauseBtn"),
  nextSentenceBtn: document.getElementById("nextSentenceBtn"),
  stopSpeechBtn: document.getElementById("stopSpeechBtn"),
  startFromBtn: document.getElementById("startFromBtn"),
  speedDownBtn: document.getElementById("speedDownBtn"),
  speedPillBtn: document.getElementById("speedPillBtn"),
  speedUpBtn: document.getElementById("speedUpBtn"),
  voiceBtn: document.getElementById("voiceBtn"),
  voiceBtnLabel: document.getElementById("voiceBtnLabel"),

  // Sheets
  sheetBackdrop: document.getElementById("sheetBackdrop"),
  zoomSheet: document.getElementById("zoomSheet"),
  zoomSheetValue: document.getElementById("zoomSheetValue"),
  zoomSlider: document.getElementById("zoomSlider"),
  zoomPresets: document.getElementById("zoomPresets"),

  pageSheet: document.getElementById("pageSheet"),
  pageJumpInput: document.getElementById("pageJumpInput"),
  pageJumpGoBtn: document.getElementById("pageJumpGoBtn"),
  pageSlider: document.getElementById("pageSlider"),

  themeSheet: document.getElementById("themeSheet"),
  darkInvertRow: document.getElementById("darkInvertRow"),
  darkInvertCheckbox: document.getElementById("darkInvertCheckbox"),

  speedSheet: document.getElementById("speedSheet"),
  speedSheetValue: document.getElementById("speedSheetValue"),
  speedSlider: document.getElementById("speedSlider"),
  speedPresets: document.getElementById("speedPresets"),

  startFromSheet: document.getElementById("startFromSheet"),
  pickOnPdfBtn: document.getElementById("pickOnPdfBtn"),
  readFromTopPageBtn: document.getElementById("readFromTopPageBtn"),
  sentencePickerList: document.getElementById("sentencePickerList"),

  voiceSheet: document.getElementById("voiceSheet"),
  refreshVoicesBtn: document.getElementById("refreshVoicesBtn"),
  allLanguagesToggle: document.getElementById("allLanguagesToggle"),
  noveltyVoicesToggle: document.getElementById("noveltyVoicesToggle"),
  voiceSearchInput: document.getElementById("voiceSearchInput"),
  voiceCountStatus: document.getElementById("voiceCountStatus"),
  voiceList: document.getElementById("voiceList"),
  voiceTipDetails: document.getElementById("voiceTipDetails"),
  voiceTipSummary: document.getElementById("voiceTipSummary"),
  voiceTipBox: document.getElementById("voiceTipBox"),

  contentsSheet: document.getElementById("contentsSheet"),
  tabContentsBtn: document.getElementById("tabContentsBtn"),
  tabBookmarksBtn: document.getElementById("tabBookmarksBtn"),
  contentsPanel: document.getElementById("contentsPanel"),
  bookmarksPanel: document.getElementById("bookmarksPanel"),
  outlineStatusBar: document.getElementById("outlineStatusBar"),
  outlineSearchInput: document.getElementById("outlineSearchInput"),
  outlineList: document.getElementById("outlineList"),
  bookmarkNoteInput: document.getElementById("bookmarkNoteInput"),
  addBookmarkBtn: document.getElementById("addBookmarkBtn"),
  bookmarksList: document.getElementById("bookmarksList"),

  foldersSheet: document.getElementById("foldersSheet"),
  newFolderNameInput: document.getElementById("newFolderNameInput"),
  createFolderBtn: document.getElementById("createFolderBtn"),
  foldersManageList: document.getElementById("foldersManageList"),

  moveFolderSheet: document.getElementById("moveFolderSheet"),
  moveFolderBookTitle: document.getElementById("moveFolderBookTitle"),
  moveFolderList: document.getElementById("moveFolderList"),
  quickNewFolderInput: document.getElementById("quickNewFolderInput"),
  quickCreateMoveBtn: document.getElementById("quickCreateMoveBtn"),

  installGuideBtn: document.getElementById("installGuideBtn"),
  installSheet: document.getElementById("installSheet"),
  installSheetTitle: document.getElementById("installSheetTitle"),
  installStatusBanner: document.getElementById("installStatusBanner"),
  installStepsList: document.getElementById("installStepsList"),
  installOfflineNote: document.getElementById("installOfflineNote"),
  offlineStatusBadge: document.getElementById("offlineStatusBadge"),
  themeColorMeta: document.getElementById("themeColorMeta")
};

// ============================================================
// Utilities
// ============================================================

function clamp(v, lo, hi) {
  return Math.min(Math.max(v, lo), hi);
}

function formatSpeed(rate) {
  const rounded = Math.round(rate * 100);
  return rounded % 10 === 0 ? `${rate.toFixed(1)}x` : `${rate.toFixed(2)}x`;
}

function escapeHTML(str) {
  return str
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function normalizeMatch(text) {
  return text.toLowerCase().replace(/[^a-z0-9\p{L}\p{N}]+/gu, " ").trim();
}

function getSelectedBook() {
  return state.books.find((b) => b.id === state.selectedBookId) || null;
}

// ============================================================
// Theme Management
// ============================================================

function applyTheme() {
  document.documentElement.dataset.theme = state.theme;
  document.documentElement.dataset.invertPdf = state.invertDarkPdf ? "true" : "false";
  localStorage.setItem("br.theme", state.theme);
  localStorage.setItem("br.invertDarkPdf", String(state.invertDarkPdf));

  const icons = { light: "☀️", sepia: "📖", dark: "🌙" };
  els.themeBtn.textContent = icons[state.theme] || "☀️";

  if (els.themeColorMeta) {
    const themeColors = { light: "#fbfbfc", sepia: "#f5eedb", dark: "#1f1f24" };
    els.themeColorMeta.setAttribute("content", themeColors[state.theme] || "#fbfbfc");
  }

  document.querySelectorAll(".theme-swatch").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.themeChoice === state.theme);
  });
  els.darkInvertRow.classList.toggle("hidden", state.theme !== "dark");
  els.darkInvertCheckbox.checked = state.invertDarkPdf;
}

// ============================================================
// Sheets & Sidebar Helpers
// ============================================================

function openSheet(sheetEl) {
  closeAllSheets();
  els.sheetBackdrop.classList.remove("hidden");
  sheetEl.classList.remove("hidden");
}

function closeAllSheets() {
  els.sheetBackdrop.classList.add("hidden");
  document.querySelectorAll(".sheet").forEach((s) => s.classList.add("hidden"));
  if (state.previewingVoiceURI) {
    stopVoicePreview();
  }
}

function setSidebarOpen(open) {
  els.sidebar.classList.toggle("open", open);
  els.sidebarBackdrop.classList.toggle("hidden", !open);
}

// ============================================================
// Library & Folder Management
// ============================================================

function makeId() {
  return typeof crypto !== "undefined" && typeof crypto.randomUUID === "function"
    ? crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

function getFolderById(folderId) {
  if (!folderId) return null;
  return state.folders.find((f) => f.id === folderId) || null;
}

function getFolderName(folderId) {
  return getFolderById(folderId)?.name || null;
}

function getActiveFolderIdForImport() {
  if (state.selectedFolderFilter === "all" || state.selectedFolderFilter === "unfiled") {
    return null;
  }
  return getFolderById(state.selectedFolderFilter) ? state.selectedFolderFilter : null;
}

function getBookCountForFilter(filter) {
  if (filter === "all") return state.books.length;
  if (filter === "unfiled") return state.books.filter((b) => !b.folderId).length;
  return state.books.filter((b) => b.folderId === filter).length;
}

function createFolder(rawName) {
  const name = (rawName || "").trim();
  if (!name) return null;
  const existing = state.folders.find((f) => f.name.toLowerCase() === name.toLowerCase());
  if (existing) return existing;

  const folder = { id: makeId(), name, createdAt: Date.now() };
  state.folders.push(folder);
  state.folders.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
  saveStoredFolders(state.folders);
  renderFolderFilterBar();
  renderFoldersManageList();
  return folder;
}

function renameFolder(folderId, rawName) {
  const name = (rawName || "").trim();
  if (!name) return;
  const target = getFolderById(folderId);
  if (!target) return;
  if (state.folders.some((f) => f.id !== folderId && f.name.toLowerCase() === name.toLowerCase())) {
    alert(`A folder named "${name}" already exists.`);
    return;
  }
  target.name = name;
  state.folders.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
  saveStoredFolders(state.folders);
  renderLibraryList();
  renderFoldersManageList();
}

async function deleteFolder(folderId) {
  const target = getFolderById(folderId);
  if (!target) return;
  if (!confirm(`Delete folder "${target.name}"? Your PDF books inside will stay safe under All.`)) {
    return;
  }
  state.folders = state.folders.filter((f) => f.id !== folderId);
  saveStoredFolders(state.folders);

  for (const book of state.books) {
    if (book.folderId === folderId) {
      book.folderId = null;
      await dbSaveBook(book);
    }
  }

  if (state.selectedFolderFilter === folderId) {
    state.selectedFolderFilter = "all";
  }
  renderLibraryList();
  renderFoldersManageList();
}

async function moveBookToFolder(bookId, folderId) {
  const book = state.books.find((b) => b.id === bookId);
  if (!book) return;
  const validFolderId = folderId && getFolderById(folderId) ? folderId : null;
  if ((book.folderId || null) === validFolderId) return;
  book.folderId = validFolderId;
  await dbSaveBook(book);
  renderLibraryList();
}

function renderFolderFilterBar() {
  if (!els.folderFilterBar) return;
  const validFolderIds = new Set(state.folders.map((f) => f.id));
  if (
    state.selectedFolderFilter !== "all" &&
    state.selectedFolderFilter !== "unfiled" &&
    !validFolderIds.has(state.selectedFolderFilter)
  ) {
    state.selectedFolderFilter = "all";
  }

  els.folderFilterBar.innerHTML = "";

  const addChip = (label, count, filterKey, isActive) => {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = `folder-chip${isActive ? " active" : ""}`;
    btn.setAttribute("role", "tab");
    btn.setAttribute("aria-selected", String(isActive));
    btn.innerHTML = `<span>${escapeHTML(label)}</span><span class="folder-chip-count">${count}</span>`;
    btn.addEventListener("click", () => {
      state.selectedFolderFilter = filterKey;
      renderLibraryList();
    });
    els.folderFilterBar.appendChild(btn);
  };

  addChip("All", getBookCountForFilter("all"), "all", state.selectedFolderFilter === "all");

  for (const folder of state.folders) {
    addChip(
      `📁 ${folder.name}`,
      getBookCountForFilter(folder.id),
      folder.id,
      state.selectedFolderFilter === folder.id
    );
  }

  const unfiledCount = getBookCountForFilter("unfiled");
  if (state.folders.length > 0 && unfiledCount > 0) {
    addChip("Unfiled", unfiledCount, "unfiled", state.selectedFolderFilter === "unfiled");
  }

  const newBtn = document.createElement("button");
  newBtn.type = "button";
  newBtn.className = "folder-chip folder-chip-add";
  newBtn.textContent = "＋ Folder";
  newBtn.title = "Create or manage folders";
  newBtn.addEventListener("click", openFoldersSheet);
  els.folderFilterBar.appendChild(newBtn);
}

function openFoldersSheet() {
  renderFoldersManageList();
  openSheet(els.foldersSheet);
  if (els.newFolderNameInput) {
    els.newFolderNameInput.value = "";
  }
}

function renderFoldersManageList() {
  if (!els.foldersManageList) return;
  els.foldersManageList.innerHTML = "";

  if (state.folders.length === 0) {
    els.foldersManageList.innerHTML = `<div class="book-list-empty">No folders yet. Enter a name above to organize your books.</div>`;
    return;
  }

  for (const folder of state.folders) {
    const count = getBookCountForFilter(folder.id);
    const row = document.createElement("div");
    row.className = "list-item-row";
    row.innerHTML = `
      <div class="list-item-main">
        <div class="list-item-title">📁 ${escapeHTML(folder.name)}</div>
        <div class="list-item-sub">${count} book${count === 1 ? "" : "s"}</div>
      </div>
      <div class="folder-manage-actions">
        <button class="icon-btn compact folder-rename-btn" type="button" title="Rename Folder" aria-label="Rename Folder">✎</button>
        <button class="book-delete-btn folder-delete-btn" type="button" title="Delete Folder" aria-label="Delete Folder">🗑</button>
      </div>
    `;

    row.addEventListener("click", (e) => {
      if (e.target.closest("button")) return;
      state.selectedFolderFilter = folder.id;
      renderLibraryList();
      closeAllSheets();
    });

    row.querySelector(".folder-rename-btn").addEventListener("click", (e) => {
      e.stopPropagation();
      const updated = prompt("Rename folder:", folder.name);
      if (updated !== null) {
        renameFolder(folder.id, updated);
      }
    });

    row.querySelector(".folder-delete-btn").addEventListener("click", async (e) => {
      e.stopPropagation();
      await deleteFolder(folder.id);
    });

    els.foldersManageList.appendChild(row);
  }
}

function openMoveFolderSheet(bookId) {
  const book = state.books.find((b) => b.id === bookId);
  if (!book) return;
  state.movingBookId = bookId;
  if (els.moveFolderBookTitle) {
    els.moveFolderBookTitle.textContent = `Choose a folder for "${book.title}"`;
  }
  if (els.quickNewFolderInput) {
    els.quickNewFolderInput.value = "";
  }
  renderMoveFolderList(book);
  openSheet(els.moveFolderSheet);
}

function renderMoveFolderList(book) {
  if (!els.moveFolderList) return;
  els.moveFolderList.innerHTML = "";

  const addOption = (label, folderId, isCurrent) => {
    const row = document.createElement("button");
    row.type = "button";
    row.className = `list-item-row${isCurrent ? " active" : ""}`;
    row.innerHTML = `
      <div class="list-item-main">
        <div class="list-item-title">${escapeHTML(label)}</div>
      </div>
      <span>${isCurrent ? "✓" : ""}</span>
    `;
    row.addEventListener("click", async () => {
      await moveBookToFolder(book.id, folderId);
      closeAllSheets();
    });
    els.moveFolderList.appendChild(row);
  };

  addOption("No Folder (Unfiled)", null, !book.folderId);
  for (const folder of state.folders) {
    addOption(`📁 ${folder.name}`, folder.id, book.folderId === folder.id);
  }
}

async function loadLibrary() {
  state.books = await dbGetAllBooks();
  const validIds = new Set(state.folders.map((f) => f.id));
  for (const book of state.books) {
    if (book.folderId && !validIds.has(book.folderId)) {
      book.folderId = null;
    }
  }
  renderLibraryList();
  if (state.books.length > 0) {
    await selectBook(state.books[0].id);
  } else {
    showEmptyState();
  }
}

function showEmptyState() {
  stopSpeech();
  state.selectedBookId = null;
  state.pdfDoc = null;
  state.pageCount = 0;
  els.bookTitleHeader.textContent = "Book Reader";
  els.readerToolbarControls.classList.add("hidden");
  els.pdfViewport.classList.add("hidden");
  els.speechBar.classList.add("hidden");
  els.emptyState.classList.remove("hidden");
}

async function importFiles(fileList) {
  const files = Array.from(fileList || []).filter((f) =>
    f.type === "application/pdf" || f.name.toLowerCase().endsWith(".pdf")
  );
  if (files.length === 0) return;

  let lastImportedId = null;
  for (const file of files) {
    try {
      const arrayBuffer = await file.arrayBuffer();
      const copyForPdf = arrayBuffer.slice(0);
      const pdfDoc = await pdfjsLib.getDocument({ data: new Uint8Array(copyForPdf) }).promise;

      let title = file.name.replace(/\.pdf$/i, "");
      let author = "";
      try {
        const meta = await pdfDoc.getMetadata();
        if (meta?.info?.Title && meta.info.Title.trim()) title = meta.info.Title.trim();
        if (meta?.info?.Author && meta.info.Author.trim()) author = meta.info.Author.trim();
      } catch { /* ignore metadata errors */ }

      const thumbnailDataUrl = await renderThumbnailDataUrl(pdfDoc);
      const book = {
        id: makeId(),
        title,
        author,
        originalFileName: file.name,
        pageCount: pdfDoc.numPages,
        lastPageIndex: 0,
        lastSentenceIndex: 0,
        bookmarks: [],
        folderId: getActiveFolderIdForImport(),
        thumbnail: thumbnailDataUrl,
        addedAt: Date.now()
      };

      await pdfDoc.destroy();
      await dbSaveBook(book, arrayBuffer);
      state.books.unshift(book);
      lastImportedId = book.id;
    } catch (err) {
      alert(`Could not import "${file.name}": ${err.message || err}`);
    }
  }

  renderLibraryList();
  if (lastImportedId) {
    setSidebarOpen(false);
    await selectBook(lastImportedId);
  }
}

async function renderThumbnailDataUrl(pdfDoc) {
  try {
    const page = await pdfDoc.getPage(1);
    const baseVp = page.getViewport({ scale: 1 });
    const scale = 120 / baseVp.width;
    const vp = page.getViewport({ scale });
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(vp.width);
    canvas.height = Math.round(vp.height);
    const ctx = canvas.getContext("2d");
    await page.render({ canvasContext: ctx, viewport: vp }).promise;
    return canvas.toDataURL("image/jpeg", 0.75);
  } catch {
    return null;
  }
}

function renderLibraryList() {
  renderFolderFilterBar();

  const query = els.librarySearchInput.value.trim().toLowerCase();
  const folderScoped =
    state.selectedFolderFilter === "all"
      ? state.books
      : state.selectedFolderFilter === "unfiled"
        ? state.books.filter((b) => !b.folderId)
        : state.books.filter((b) => b.folderId === state.selectedFolderFilter);

  const filtered = query
    ? folderScoped.filter((b) => {
        const folderName = getFolderName(b.folderId) || "";
        return (
          b.title.toLowerCase().includes(query) ||
          (b.author && b.author.toLowerCase().includes(query)) ||
          b.originalFileName.toLowerCase().includes(query) ||
          folderName.toLowerCase().includes(query)
        );
      })
    : folderScoped;

  els.bookList.innerHTML = "";
  if (filtered.length === 0) {
    if (state.books.length === 0) {
      els.bookList.innerHTML = `<div class="book-list-empty"><div>No books yet. Tap <strong>+ Upload PDF</strong> above.</div></div>`;
    } else {
      const scopeLabel =
        state.selectedFolderFilter === "all"
          ? "your library"
          : state.selectedFolderFilter === "unfiled"
            ? "Unfiled"
            : `"${escapeHTML(getFolderName(state.selectedFolderFilter) || "this folder")}"`;
      const emptyEl = document.createElement("div");
      emptyEl.className = "book-list-empty";
      emptyEl.innerHTML = `
        <div>No books ${query ? "matching your search " : ""}in ${scopeLabel}.</div>
        <button type="button" class="ghost-btn show-all-books-btn">Show All Books</button>
      `;
      emptyEl.querySelector(".show-all-books-btn").addEventListener("click", () => {
        state.selectedFolderFilter = "all";
        els.librarySearchInput.value = "";
        renderLibraryList();
      });
      els.bookList.appendChild(emptyEl);
    }
    return;
  }

  for (const book of filtered) {
    const pct = book.pageCount <= 1 ? 100 : Math.round(((book.lastPageIndex + 1) / book.pageCount) * 100);
    const folderLabel = state.selectedFolderFilter === "all" ? getFolderName(book.folderId) : null;
    const row = document.createElement("div");
    row.className = `book-row${book.id === state.selectedBookId ? " selected" : ""}`;
    row.innerHTML = `
      ${book.thumbnail
        ? `<img class="book-cover" src="${book.thumbnail}" alt="" />`
        : `<div class="book-cover">📄</div>`}
      <div class="book-meta">
        <div class="book-meta-title">${escapeHTML(book.title)}</div>
        ${book.author ? `<div style="font-size:11px;color:var(--text-secondary);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${escapeHTML(book.author)}</div>` : ""}
        ${folderLabel ? `<div class="book-folder-badge">📁 ${escapeHTML(folderLabel)}</div>` : ""}
        <div class="book-progress-track"><div class="book-progress-fill" style="width:${pct}%"></div></div>
        <div class="book-meta-sub">
          <span>Page ${book.lastPageIndex + 1} / ${book.pageCount}</span>
          <span>${book.bookmarks?.length ? `🔖${book.bookmarks.length} · ` : ""}${pct}%</span>
        </div>
      </div>
      <div class="book-row-actions">
        <button class="book-folder-btn${book.folderId ? " assigned" : ""}" type="button" title="Move to Folder" aria-label="Move to Folder">📁</button>
        <button class="book-delete-btn" type="button" title="Remove Book" aria-label="Remove Book">🗑</button>
      </div>
    `;

    row.addEventListener("click", (e) => {
      if (e.target.closest(".book-row-actions")) return;
      setSidebarOpen(false);
      selectBook(book.id);
    });

    row.querySelector(".book-folder-btn").addEventListener("click", (e) => {
      e.stopPropagation();
      openMoveFolderSheet(book.id);
    });

    row.querySelector(".book-delete-btn").addEventListener("click", async (e) => {
      e.stopPropagation();
      if (!confirm(`Remove "${book.title}" from your library?`)) return;
      await dbDeleteBook(book.id);
      state.books = state.books.filter((b) => b.id !== book.id);
      renderLibraryList();
      if (state.selectedBookId === book.id) {
        if (state.books.length > 0) {
          await selectBook(state.books[0].id);
        } else {
          showEmptyState();
        }
      }
    });

    els.bookList.appendChild(row);
  }
}

async function persistBookProgress(book) {
  if (!book) return;
  await dbSaveBook(book);
  renderLibraryList();
}

// ============================================================
// Book Loading & PDF Rendering + Zoom
// ============================================================

async function selectBook(bookId) {
  const book = state.books.find((b) => b.id === bookId);
  if (!book) return;

  stopSpeech();
  setPickStartMode(false);
  state.selectedBookId = bookId;
  state.pageSentenceCache.clear();
  state.pageRenderStates.clear();
  state.outlineItems = [];
  state.outlineSource = "embedded";
  state.extractingOutline = true;
  state.outlineToken += 1;
  const myOutlineToken = state.outlineToken;

  renderLibraryList();
  els.bookTitleHeader.textContent = book.title;
  els.emptyState.classList.add("hidden");
  els.readerToolbarControls.classList.remove("hidden");
  els.pdfViewport.classList.remove("hidden");
  els.speechBar.classList.remove("hidden");

  if (state.pdfDoc) {
    try { await state.pdfDoc.destroy(); } catch { /* ignore */ }
    state.pdfDoc = null;
  }

  const data = await dbGetFileData(bookId);
  if (!data) {
    alert("PDF data not found in offline storage.");
    return;
  }

  const pdfDoc = await pdfjsLib.getDocument({ data: new Uint8Array(data.slice(0)) }).promise;
  state.pdfDoc = pdfDoc;
  state.pageCount = pdfDoc.numPages;
  state.currentPageIndex = clamp(book.lastPageIndex || 0, 0, Math.max(0, pdfDoc.numPages - 1));
  state.currentSentencePage = state.currentPageIndex;
  state.currentSentenceIndex = book.lastSentenceIndex || 0;
  state.zoomMode = "fit";

  await buildPagePlaceholders();
  updatePageIndicators();
  updateZoomIndicators();
  scrollToPage(state.currentPageIndex, false);
  getSentencesForPage(state.currentPageIndex).catch(() => {});

  // Extract outline (embedded first, then automatic TOC / heading extraction) in background.
  extractOutlineWithFallback(pdfDoc).then((result) => {
    if (state.outlineToken !== myOutlineToken) return;
    state.outlineItems = result.items;
    state.outlineSource = result.source;
    state.extractingOutline = false;
    if (!els.contentsSheet.classList.contains("hidden")) {
      renderContentsPanel();
    }
  });
}

async function computeFitScale() {
  if (!state.pdfDoc) return 1.0;
  const page = await state.pdfDoc.getPage(state.currentPageIndex + 1);
  const baseVp = page.getViewport({ scale: 1.0 });
  const horizontalPad = window.innerWidth <= 640 ? 14 : 28;
  const availableWidth = Math.max(240, els.pdfViewport.clientWidth - horizontalPad);
  return clamp(availableWidth / baseVp.width, 0.25, 4.0);
}

async function buildPagePlaceholders() {
  if (state.pageObserver) {
    state.pageObserver.disconnect();
  }
  state.renderGeneration += 1;
  state.pageRenderStates.clear();
  state.pageWrappers = [];
  els.pdfPagesContainer.innerHTML = "";

  if (!state.pdfDoc) return;

  if (state.zoomMode === "fit") {
    state.scale = await computeFitScale();
  }

  const firstPage = await state.pdfDoc.getPage(1);
  const defaultVp = firstPage.getViewport({ scale: state.scale });

  for (let i = 0; i < state.pageCount; i++) {
    const wrapper = document.createElement("div");
    wrapper.className = "pdf-page-wrapper";
    wrapper.dataset.pageIndex = String(i);
    wrapper.style.width = `${Math.round(defaultVp.width)}px`;
    wrapper.style.height = `${Math.round(defaultVp.height)}px`;

    const canvas = document.createElement("canvas");
    canvas.className = "pdf-page-canvas";
    canvas.style.width = "100%";
    canvas.style.height = "100%";

    const highlightLayer = document.createElement("div");
    highlightLayer.className = "pdf-highlight-layer";

    wrapper.appendChild(canvas);
    wrapper.appendChild(highlightLayer);
    wrapper.addEventListener("click", (e) => handlePageClick(i, wrapper, e));
    wrapper.addEventListener("dblclick", (e) => handlePageDoubleClick(i, wrapper, e));

    els.pdfPagesContainer.appendChild(wrapper);
    state.pageWrappers.push(wrapper);
  }

  state.pageObserver = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (entry.isIntersecting) {
          const idx = parseInt(entry.target.dataset.pageIndex, 10);
          renderPage(idx);
          if (idx > 0) renderPage(idx - 1);
          if (idx + 1 < state.pageCount) renderPage(idx + 1);
        }
      }
    },
    { root: els.pdfViewport, rootMargin: "450px 0px" }
  );

  for (const w of state.pageWrappers) {
    state.pageObserver.observe(w);
  }

  renderPage(state.currentPageIndex);
}

async function renderPage(pageIndex) {
  if (!state.pdfDoc || pageIndex < 0 || pageIndex >= state.pageCount) return;
  const gen = state.renderGeneration;
  const existing = state.pageRenderStates.get(pageIndex);
  if (existing && (existing.rendering || Math.abs(existing.scale - state.scale) < 0.005)) {
    return;
  }

  state.pageRenderStates.set(pageIndex, { scale: state.scale, rendering: true });
  const wrapper = state.pageWrappers[pageIndex];
  if (!wrapper) return;

  try {
    const page = await state.pdfDoc.getPage(pageIndex + 1);
    if (gen !== state.renderGeneration) return;

    const viewport = page.getViewport({ scale: state.scale });
    // Keep total canvas pixels under iOS Safari's ~16.7M pixel limit so high zoom never renders blank.
    const maxCanvasPixels = 10_000_000;
    const baseDpr = Math.min(window.devicePixelRatio || 1, 2.5);
    const maxSafeDpr = Math.sqrt(maxCanvasPixels / Math.max(1, viewport.width * viewport.height));
    const dpr = clamp(Math.min(baseDpr, maxSafeDpr), 1, 2.5);

    wrapper.style.width = `${Math.round(viewport.width)}px`;
    wrapper.style.height = `${Math.round(viewport.height)}px`;

    const canvas = wrapper.querySelector(".pdf-page-canvas");
    canvas.width = Math.round(viewport.width * dpr);
    canvas.height = Math.round(viewport.height * dpr);

    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    await page.render({ canvasContext: ctx, viewport }).promise;
    if (gen !== state.renderGeneration) return;

    state.pageRenderStates.set(pageIndex, { scale: state.scale, rendering: false });
    evictDistantCanvases(pageIndex);
    if (state.currentSentence && state.currentSentence.pageIndex === pageIndex) {
      drawActiveSentenceHighlight();
    }
  } catch {
    state.pageRenderStates.delete(pageIndex);
  }
}

function evictDistantCanvases(anchorPageIndex) {
  if (state.pageRenderStates.size <= 12) return;
  for (const [idx, info] of state.pageRenderStates.entries()) {
    if (info.rendering) continue;
    if (Math.abs(idx - anchorPageIndex) > 5 && Math.abs(idx - state.currentPageIndex) > 5) {
      const w = state.pageWrappers[idx];
      const canvas = w?.querySelector(".pdf-page-canvas");
      if (canvas) {
        canvas.width = 0;
        canvas.height = 0;
      }
      state.pageRenderStates.delete(idx);
    }
  }
}

async function applyZoom(mode, newScale = null) {
  if (!state.pdfDoc) return;

  // Preserve vertical reading anchor ratio across zoom changes.
  const prevScrollRatio =
    els.pdfViewport.scrollHeight > 0
      ? els.pdfViewport.scrollTop / els.pdfViewport.scrollHeight
      : 0;

  if (mode === "fit") {
    state.zoomMode = "fit";
    state.scale = await computeFitScale();
  } else {
    state.zoomMode = "custom";
    state.scale = clamp(newScale, 0.25, 4.0);
  }

  state.renderGeneration += 1;
  state.pageRenderStates.clear();

  // Resize all page wrappers immediately for crisp feedback.
  const page = await state.pdfDoc.getPage(state.currentPageIndex + 1);
  const vp = page.getViewport({ scale: state.scale });
  for (const w of state.pageWrappers) {
    w.style.width = `${Math.round(vp.width)}px`;
    w.style.height = `${Math.round(vp.height)}px`;
  }

  updateZoomIndicators();

  els.pdfViewport.scrollTop = Math.round(prevScrollRatio * els.pdfViewport.scrollHeight);

  // Re-render current and adjacent visible pages.
  for (let i = Math.max(0, state.currentPageIndex - 1); i <= Math.min(state.pageCount - 1, state.currentPageIndex + 1); i++) {
    renderPage(i);
  }
  drawActiveSentenceHighlight();
}

function zoomIn() {
  const next = ZOOM_STOPS.find((s) => s > state.scale + 0.02) || 4.0;
  applyZoom("custom", next);
}

function zoomOut() {
  const prev = [...ZOOM_STOPS].reverse().find((s) => s < state.scale - 0.02) || 0.25;
  applyZoom("custom", prev);
}

function updateZoomIndicators() {
  const pct = `${Math.round(state.scale * 100)}%`;
  els.zoomPillBtn.textContent = state.zoomMode === "fit" ? "Fit" : pct;
  els.zoomSheetValue.textContent = pct;
  els.zoomSlider.value = String(clamp(state.scale, 0.25, 4.0));
  els.zoomOutBtn.disabled = state.scale <= 0.26;
  els.zoomInBtn.disabled = state.scale >= 3.99;

  els.zoomPresets.innerHTML = "";
  const fitBtn = document.createElement("button");
  fitBtn.className = `preset-btn${state.zoomMode === "fit" ? " active" : ""}`;
  fitBtn.textContent = "Fit";
  fitBtn.addEventListener("click", () => applyZoom("fit"));
  els.zoomPresets.appendChild(fitBtn);

  for (const p of ZOOM_PRESETS) {
    const btn = document.createElement("button");
    const isSel = state.zoomMode === "custom" && Math.abs(state.scale - p) < 0.03;
    btn.className = `preset-btn${isSel ? " active" : ""}`;
    btn.textContent = `${Math.round(p * 100)}%`;
    btn.addEventListener("click", () => applyZoom("custom", p));
    els.zoomPresets.appendChild(btn);
  }
}

function scrollToPage(pageIndex, smooth = true) {
  const clamped = clamp(pageIndex, 0, Math.max(0, state.pageCount - 1));
  state.currentPageIndex = clamped;
  const wrapper = state.pageWrappers[clamped];
  if (wrapper) {
    wrapper.scrollIntoView({ behavior: smooth ? "smooth" : "auto", block: "start" });
  }
  renderPage(clamped);
  updatePageIndicators();
  const book = getSelectedBook();
  if (book && book.lastPageIndex !== clamped) {
    book.lastPageIndex = clamped;
    persistBookProgress(book);
  }
}

function updatePageIndicators() {
  els.pagePillBtn.textContent = `${state.currentPageIndex + 1} / ${Math.max(1, state.pageCount)}`;
  els.pageJumpInput.max = String(Math.max(1, state.pageCount));
  els.pageJumpInput.value = String(state.currentPageIndex + 1);
  els.pageSlider.max = String(Math.max(1, state.pageCount));
  els.pageSlider.value = String(state.currentPageIndex + 1);

  const book = getSelectedBook();
  const bookmarked = !!book?.bookmarks?.some((bm) => bm.pageIndex === state.currentPageIndex);
  els.bookmarkToggleBtn.textContent = bookmarked ? "★" : "☆";
  els.bookmarkToggleBtn.classList.toggle("bookmarked", bookmarked);
}

// Track current page as user scrolls
let scrollTimer = null;
els.pdfViewport.addEventListener("scroll", () => {
  if (scrollTimer) clearTimeout(scrollTimer);
  scrollTimer = setTimeout(() => {
    if (!state.pageWrappers.length) return;
    const viewportMid = els.pdfViewport.getBoundingClientRect().top + els.pdfViewport.clientHeight * 0.35;
    let bestIdx = state.currentPageIndex;
    let bestDist = Infinity;
    for (let i = 0; i < state.pageWrappers.length; i++) {
      const rect = state.pageWrappers[i].getBoundingClientRect();
      const dist = Math.abs(rect.top - viewportMid);
      if (rect.top <= viewportMid && rect.bottom >= viewportMid) {
        bestIdx = i;
        break;
      }
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = i;
      }
    }
    if (bestIdx !== state.currentPageIndex) {
      state.currentPageIndex = bestIdx;
      updatePageIndicators();
      if (state.playbackState === "stopped") {
        state.currentSentencePage = bestIdx;
        state.currentSentenceIndex = 0;
      }
      const book = getSelectedBook();
      if (book) {
        book.lastPageIndex = bestIdx;
        persistBookProgress(book);
      }
    }
  }, 110);
});

// Two-finger pinch-to-zoom on iPad touchscreens
let pinchStartDist = 0;
let pinchStartScale = 1.0;
els.pdfViewport.addEventListener(
  "touchstart",
  (e) => {
    if (e.touches.length === 2) {
      pinchStartDist = Math.hypot(
        e.touches[0].clientX - e.touches[1].clientX,
        e.touches[0].clientY - e.touches[1].clientY
      );
      pinchStartScale = state.scale;
    }
  },
  { passive: true }
);

let pinchAppliedScale = null;
els.pdfViewport.addEventListener(
  "touchmove",
  (e) => {
    if (e.touches.length === 2 && pinchStartDist > 0) {
      const dist = Math.hypot(
        e.touches[0].clientX - e.touches[1].clientX,
        e.touches[0].clientY - e.touches[1].clientY
      );
      pinchAppliedScale = clamp(pinchStartScale * (dist / pinchStartDist), 0.25, 4.0);
    }
  },
  { passive: true }
);

els.pdfViewport.addEventListener(
  "touchend",
  () => {
    if (pinchAppliedScale !== null) {
      const target = pinchAppliedScale;
      pinchAppliedScale = null;
      pinchStartDist = 0;
      if (Math.abs(target - state.scale) > 0.04) {
        applyZoom("custom", target);
      }
    }
  },
  { passive: true }
);

window.addEventListener("resize", () => {
  if (state.pdfDoc && state.zoomMode === "fit") {
    applyZoom("fit");
  }
});

// ============================================================
// Sentence Extraction with Normalized Bounding Boxes
// ============================================================

async function getSentencesForPage(pageIndex) {
  if (state.pageSentenceCache.has(pageIndex)) {
    return state.pageSentenceCache.get(pageIndex);
  }
  if (!state.pdfDoc || pageIndex < 0 || pageIndex >= state.pageCount) return [];

  const page = await state.pdfDoc.getPage(pageIndex + 1);
  const vp = page.getViewport({ scale: 1.0 });
  const textContent = await page.getTextContent();
  const rawItems = textContent.items || [];

  // Build positioned items with normalized 0..1 coordinates in top-left viewport space.
  const positioned = [];
  for (const item of rawItems) {
    const str = (item.str || "").replace(/\u00AD/g, "");
    if (!str.trim()) continue;

    const tx = pdfjsLib.Util.transform(vp.transform, item.transform);
    const fontHeight = Math.max(Math.hypot(tx[2], tx[3]), Math.abs(item.height || 10));
    const x = tx[4];
    const yTop = tx[5] - fontHeight;
    const width = Math.max(item.width || 4, 4);

    positioned.push({
      str,
      xNorm: clamp(x / vp.width, 0, 1),
      yNorm: clamp(yTop / vp.height, 0, 1),
      wNorm: clamp(width / vp.width, 0.005, 1),
      hNorm: clamp((fontHeight * 1.18) / vp.height, 0.008, 0.2),
      yCenter: yTop + fontHeight / 2,
      fontHeight,
      hasEOL: !!item.hasEOL
    });
  }

  if (positioned.length === 0) {
    state.pageSentenceCache.set(pageIndex, []);
    return [];
  }

  // Group items into visual lines and paragraphs, tracking item indices for each character.
  const paragraphs = [];
  let currentPara = { text: "", charItemIndex: [] };

  for (let idx = 0; idx < positioned.length; idx++) {
    const cur = positioned[idx];
    const prev = idx > 0 ? positioned[idx - 1] : null;

    if (prev) {
      const verticalGap = Math.abs(cur.yCenter - prev.yCenter);
      const lineStep = Math.max(prev.fontHeight, cur.fontHeight);
      if (verticalGap > lineStep * 1.65) {
        if (currentPara.text.trim()) paragraphs.push(currentPara);
        currentPara = { text: "", charItemIndex: [] };
      } else if (verticalGap > lineStep * 0.55) {
        // Line wrap: rejoin hyphenated words if needed.
        if (currentPara.text.endsWith("-") && /[A-Za-z]$/.test(currentPara.text.slice(0, -1)) && /^[A-Za-z]/.test(cur.str)) {
          currentPara.text = currentPara.text.slice(0, -1);
          currentPara.charItemIndex.pop();
        } else if (currentPara.text && !currentPara.text.endsWith(" ")) {
          currentPara.text += " ";
          currentPara.charItemIndex.push(idx - 1);
        }
      } else if (currentPara.text && !currentPara.text.endsWith(" ") && !cur.str.startsWith(" ")) {
        currentPara.text += " ";
        currentPara.charItemIndex.push(idx - 1);
      }
    }

    const cleaned = cur.str.replace(/[ \t\u00A0]+/g, " ");
    for (let c = 0; c < cleaned.length; c++) {
      currentPara.text += cleaned[c];
      currentPara.charItemIndex.push(idx);
    }
  }
  if (currentPara.text.trim()) paragraphs.push(currentPara);

  const segmenter =
    typeof Intl !== "undefined" && Intl.Segmenter
      ? new Intl.Segmenter(undefined, { granularity: "sentence" })
      : null;

  const sentences = [];
  let sentenceIdx = 0;

  for (const para of paragraphs) {
    const segments = [];
    if (segmenter) {
      for (const seg of segmenter.segment(para.text)) {
        segments.push({ text: seg.segment, start: seg.index, end: seg.index + seg.segment.length });
      }
    } else {
      const regex = /[^.!?]+[.!?]*\s*/g;
      let m;
      while ((m = regex.exec(para.text)) !== null) {
        segments.push({ text: m[0], start: m.index, end: m.index + m[0].length });
      }
    }

    const paraStartCount = sentences.length;
    for (const seg of segments) {
      const trimmed = seg.text.trim();
      if (!trimmed || !/[\p{L}\p{N}]/u.test(trimmed)) continue;

      const leadSpaces = seg.text.indexOf(trimmed);
      const start = seg.start + Math.max(0, leadSpaces);
      const end = start + trimmed.length;

      const itemIndices = new Set();
      for (let c = start; c < Math.min(end, para.charItemIndex.length); c++) {
        itemIndices.add(para.charItemIndex[c]);
      }

      const boxes = mergeBoxesByLine(
        Array.from(itemIndices).map((i) => ({
          x: positioned[i].xNorm,
          y: positioned[i].yNorm,
          w: positioned[i].wNorm,
          h: positioned[i].hNorm
        }))
      );

      sentences.push({
        id: `${pageIndex}-${sentenceIdx}`,
        pageIndex,
        sentenceIndex: sentenceIdx,
        text: trimmed,
        boxes,
        isParagraphEnd: false
      });
      sentenceIdx += 1;
    }

    if (sentences.length > paraStartCount) {
      sentences[sentences.length - 1].isParagraphEnd = true;
    }
  }

  state.pageSentenceCache.set(pageIndex, sentences);
  return sentences;
}

function mergeBoxesByLine(boxes) {
  if (boxes.length <= 1) return boxes;
  const sorted = [...boxes].sort((a, b) => (Math.abs(a.y - b.y) < 0.01 ? a.x - b.x : a.y - b.y));
  const merged = [];
  for (const box of sorted) {
    const last = merged[merged.length - 1];
    if (last && Math.abs(last.y - box.y) < Math.max(last.h, box.h) * 0.65) {
      const minX = Math.min(last.x, box.x);
      const maxX = Math.max(last.x + last.w, box.x + box.w);
      const minY = Math.min(last.y, box.y);
      const maxY = Math.max(last.y + last.h, box.y + box.h);
      last.x = minX;
      last.y = minY;
      last.w = maxX - minX;
      last.h = maxY - minY;
    } else {
      merged.push({ ...box });
    }
  }
  return merged;
}

// ============================================================
// Highlighting & Picking Start Position on PDF
// ============================================================

function clearAllHighlights() {
  for (const wrapper of state.pageWrappers) {
    const layer = wrapper.querySelector(".pdf-highlight-layer");
    if (layer) layer.innerHTML = "";
  }
}

function drawActiveSentenceHighlight() {
  clearAllHighlights();
  const sentence = state.currentSentence;
  if (!sentence) return;

  const wrapper = state.pageWrappers[sentence.pageIndex];
  if (!wrapper) return;
  const layer = wrapper.querySelector(".pdf-highlight-layer");
  if (!layer) return;

  for (const box of sentence.boxes) {
    const rect = document.createElement("div");
    rect.className = "pdf-highlight-rect";
    rect.style.left = `${(box.x * 100).toFixed(2)}%`;
    rect.style.top = `${(box.y * 100).toFixed(2)}%`;
    rect.style.width = `${(box.w * 100).toFixed(2)}%`;
    rect.style.height = `${(box.h * 100).toFixed(2)}%`;
    layer.appendChild(rect);
  }
}

function scrollSentenceIntoView(sentence) {
  const wrapper = state.pageWrappers[sentence.pageIndex];
  if (!wrapper) return;
  const firstBox = sentence.boxes[0];
  if (!firstBox) {
    scrollToPage(sentence.pageIndex, true);
    return;
  }

  const pageTop = wrapper.offsetTop;
  const targetY = pageTop + firstBox.y * wrapper.clientHeight;
  const viewTop = els.pdfViewport.scrollTop;
  const viewBottom = viewTop + els.pdfViewport.clientHeight;
  if (targetY < viewTop + 60 || targetY > viewBottom - 100) {
    els.pdfViewport.scrollTo({
      top: Math.max(0, targetY - els.pdfViewport.clientHeight * 0.28),
      behavior: "smooth"
    });
  }
}

function setPickStartMode(active) {
  state.isPickingStartPoint = active;
  els.pickStartBanner.classList.toggle("hidden", !active);
  els.pdfViewport.classList.toggle("picking-start", active);
}

function startReadingAtClickPoint(pageIndex, wrapper, event) {
  const rect = wrapper.getBoundingClientRect();
  const xNorm = clamp((event.clientX - rect.left) / rect.width, 0, 1);
  const yNorm = clamp((event.clientY - rect.top) / rect.height, 0, 1);

  const pickAndPlay = (sentences) => {
    if (sentences.length === 0) return;

    let bestIdx = 0;
    let bestDist = Infinity;

    for (let i = 0; i < sentences.length; i++) {
      for (const box of sentences[i].boxes) {
        const dx = xNorm < box.x ? box.x - xNorm : xNorm > box.x + box.w ? xNorm - (box.x + box.w) : 0;
        const dy = yNorm < box.y ? box.y - yNorm : yNorm > box.y + box.h ? yNorm - (box.y + box.h) : 0;
        // Weight vertical proximity slightly more so tapping margin picks that line.
        const dist = Math.hypot(dx * 0.5, dy * 1.4);
        if (dist < bestDist) {
          bestDist = dist;
          bestIdx = i;
        }
      }
    }

    setPickStartMode(false);
    playFrom(pageIndex, bestIdx);
  };

  const cached = state.pageSentenceCache.get(pageIndex);
  if (cached) {
    pickAndPlay(cached);
    return;
  }

  if ("speechSynthesis" in window) {
    try {
      const primer = new SpeechSynthesisUtterance(" ");
      primer.volume = 0;
      window.speechSynthesis.speak(primer);
    } catch { /* ignore */ }
  }

  getSentencesForPage(pageIndex).then(pickAndPlay);
}

function handlePageClick(pageIndex, wrapper, event) {
  if (state.isPickingStartPoint || event.altKey) {
    event.preventDefault();
    startReadingAtClickPoint(pageIndex, wrapper, event);
  }
}

function handlePageDoubleClick(pageIndex, wrapper, event) {
  event.preventDefault();
  startReadingAtClickPoint(pageIndex, wrapper, event);
}

// ============================================================
// Automatic Table of Contents & Section Extraction
// ============================================================

async function extractOutlineWithFallback(pdfDoc) {
  // 1. Embedded PDF outline
  try {
    const embeddedRaw = await pdfDoc.getOutline();
    if (embeddedRaw && embeddedRaw.length > 0) {
      const items = [];
      let counter = 0;

      const walk = async (nodes, depth) => {
        for (const node of nodes) {
          const title = (node.title || "").trim();
          let pageIndex = -1;
          try {
            let dest = node.dest;
            if (typeof dest === "string") {
              dest = await pdfDoc.getDestination(dest);
            }
            if (Array.isArray(dest) && dest[0]) {
              if (typeof dest[0] === "number") {
                pageIndex = dest[0];
              } else {
                pageIndex = await pdfDoc.getPageIndex(dest[0]);
              }
            }
          } catch { /* ignore unresolvable dest */ }

          if (title && pageIndex >= 0 && pageIndex < pdfDoc.numPages) {
            items.push({ id: `emb-${counter++}`, title, pageIndex, depth });
          }
          if (node.items && node.items.length > 0) {
            await walk(node.items, depth + 1);
          }
        }
      };

      await walk(embeddedRaw, 0);
      if (items.length > 0) {
        return { items, source: "embedded" };
      }
    }
  } catch { /* fall through to auto-extraction */ }

  // Extract styled visual lines across pages
  const pageLines = await extractStyledLinesForDocument(pdfDoc);

  // 2. Printed Table of Contents page(s)
  const tocItems = extractFromPrintedTOCPages(pageLines, pdfDoc.numPages);
  if (tocItems.length >= 2) {
    return { items: tocItems, source: "tableOfContentsPage" };
  }

  // 3. Typography & heading detection across pages
  const detected = detectSectionsFromTypography(pageLines);
  if (detected.length > 0) {
    return { items: detected, source: "detectedSections" };
  }

  return { items: [], source: "embedded" };
}

async function extractStyledLinesForDocument(pdfDoc) {
  const pages = [];
  const totalPages = pdfDoc.numPages;

  for (let p = 0; p < totalPages; p++) {
    try {
      const page = await pdfDoc.getPage(p + 1);
      const tc = await page.getTextContent();
      const styles = tc.styles || {};
      const linesMap = [];

      for (const item of tc.items || []) {
        const text = (item.str || "").replace(/\u00AD/g, "").trim();
        if (!text) continue;
        const y = Math.round(item.transform[5] / 3) * 3;
        const fontSize = Math.max(Math.hypot(item.transform[2], item.transform[3]), item.height || 0);
        const fontName = (item.fontName || "").toLowerCase();
        const fontFamily = (styles[item.fontName]?.fontFamily || "").toLowerCase();
        const isBold = /bold|black|heavy|semibold|demi/.test(fontName) || /bold/.test(fontFamily);

        let group = linesMap.find((g) => Math.abs(g.y - y) <= Math.max(4, fontSize * 0.45));
        if (!group) {
          group = { y, parts: [], sizeWeight: 0, weightedSize: 0, boldChars: 0, totalChars: 0 };
          linesMap.push(group);
        }
        group.parts.push({ x: item.transform[4], text });
        group.weightedSize += fontSize * text.length;
        group.sizeWeight += text.length;
        if (isBold) group.boldChars += text.length;
        group.totalChars += text.length;
      }

      // PDF y-axis increases upward, so sort descending by y for reading order.
      linesMap.sort((a, b) => b.y - a.y);
      const totalLines = linesMap.length;
      const lines = linesMap
        .map((g, idx) => {
          g.parts.sort((a, b) => a.x - b.x);
          const text = g.parts.map((pt) => pt.text).join(" ").replace(/\s+/g, " ").trim();
          return {
            text,
            pageIndex: p,
            lineIndex: idx,
            totalLinesOnPage: totalLines,
            fontSize: g.sizeWeight > 0 ? g.weightedSize / g.sizeWeight : 0,
            isBold: g.totalChars > 0 && g.boldChars / g.totalChars >= 0.65
          };
        })
        .filter((l) => l.text.length > 0);

      pages.push(lines);
    } catch {
      pages.push([]);
    }
  }
  return pages;
}

function isTOCHeadingLine(text) {
  const norm = text.trim().toLowerCase().replace(/\s+/g, " ");
  return norm === "contents" || norm === "table of contents" || norm === "brief contents" || norm === "detailed contents";
}

function parseTOCEntryLine(text, maxPage, allowLoose) {
  const trimmed = text.trim();
  if (trimmed.length < 4 || trimmed.length > 140 || isTOCHeadingLine(trimmed)) return null;

  const regex = allowLoose
    ? /^(.+?)(?:\s*(?:\.\s*){2,}|\s*[–—_]{2,}\s*|\s{2,}|\t+|\s+)(\d{1,4})$/
    : /^(.+?)(?:\s*(?:\.\s*){2,}|\s*[–—_]{2,}\s*|\s{2,}|\t+)(\d{1,4})$/;

  const match = trimmed.match(regex);
  if (!match) return null;

  const pageNum = parseInt(match[2], 10);
  if (!Number.isFinite(pageNum) || pageNum < 1 || pageNum > Math.max(maxPage + 40, maxPage * 2)) return null;
  if (pageNum >= 1900 && pageNum <= 2100 && maxPage < 1500) return null;

  const title = match[1].replace(/[\s.·•–—_\t-]+$/g, "").trim();
  if (title.length < 2 || !/\p{L}/u.test(title)) return null;
  if (/^(copyright|isbn|page |published|printed)/i.test(title)) return null;

  let depth = 1;
  if (/^(part|book|volume)\s+/i.test(title)) depth = 0;
  else if (/^\d+\.\d+\.\d+/.test(title)) depth = 3;
  else if (/^\d+\.\d+/.test(title)) depth = 2;

  return { title, printedPage: pageNum, depth };
}

function extractFromPrintedTOCPages(pageLines, pageCount) {
  const scanLimit = Math.min(pageLines.length, 20);
  const tocPages = new Set();
  const rawEntries = [];
  let active = false;
  let runPages = 0;

  for (let p = 0; p < scanLimit; p++) {
    const lines = pageLines[p] || [];
    if (!lines.length) {
      if (active) break;
      continue;
    }

    const hasHeading = lines.slice(0, 6).some((l) => isTOCHeadingLine(l.text));
    const parsed = lines.map((l) => parseTOCEntryLine(l.text, pageCount, hasHeading || active)).filter(Boolean);

    if ((hasHeading && parsed.length >= 2) || (active && parsed.length >= 2 && runPages < 8) || (!active && parsed.length >= 4)) {
      tocPages.add(p);
      rawEntries.push(...parsed);
      active = true;
      runPages += 1;
    } else if (hasHeading && parsed.length === 0 && p + 1 < scanLimit) {
      tocPages.add(p);
      active = true;
    } else if (active) {
      break;
    }
  }

  if (rawEntries.length < 2) return [];

  // Calibrate offset between printed page numbers and 0-based PDF page indices.
  const votes = new Map();
  for (const entry of rawEntries.slice(0, 10)) {
    const fullKey = normalizeMatch(entry.title);
    const stripped = normalizeMatch(
      entry.title.replace(/^(?:(?:part|book|chapter|unit|module|lesson|section|appendix)\s+(?:\d+|[a-z]|[ivxlcdm]+)\s*[:.\-–—]?\s*|\d+(?:\.\d+)*\.?\s+)/i, "")
    );
    const matchKey = stripped.length >= 4 ? stripped : fullKey;
    if (matchKey.length < 3) continue;

    const expected = entry.printedPage - 1;
    const lo = Math.max(0, expected - 20);
    const hi = Math.min(pageLines.length - 1, expected + 80);

    for (let cp = lo; cp <= hi; cp++) {
      if (tocPages.has(cp)) continue;
      const hit = (pageLines[cp] || []).slice(0, 12).some((line) => {
        const norm = normalizeMatch(line.text);
        return norm === fullKey || norm === matchKey || (fullKey.length >= 6 && norm.includes(fullKey)) || (matchKey.length >= 6 && norm.startsWith(matchKey));
      });
      if (hit) {
        const offset = cp - expected;
        votes.set(offset, (votes.get(offset) || 0) + 1);
        break;
      }
    }
  }

  let bestOffset = 0;
  let bestCount = -1;
  for (const [offset, count] of votes.entries()) {
    if (count > bestCount || (count === bestCount && offset >= 0 && bestOffset < 0)) {
      bestOffset = offset;
      bestCount = count;
    }
  }

  const minDepth = Math.min(...rawEntries.map((e) => e.depth));
  const seen = new Set();
  const items = [];
  rawEntries.forEach((entry, idx) => {
    const pageIndex = clamp(entry.printedPage - 1 + bestOffset, 0, pageCount - 1);
    const key = `${pageIndex}|${normalizeMatch(entry.title)}`;
    if (seen.has(key)) return;
    seen.add(key);
    items.push({
      id: `toc-${idx}-${pageIndex}`,
      title: entry.title,
      pageIndex,
      depth: clamp(entry.depth - minDepth, 0, 3)
    });
  });
  return items;
}

function detectSectionsFromTypography(pageLines) {
  // Compute character-weighted median body font size
  const weights = new Map();
  let totalWeight = 0;
  for (const lines of pageLines) {
    for (const l of lines) {
      if (l.fontSize > 0) {
        const bucket = Math.round(l.fontSize * 2);
        weights.set(bucket, (weights.get(bucket) || 0) + l.text.length);
        totalWeight += l.text.length;
      }
    }
  }
  let bodyFontSize = 0;
  if (totalWeight > 0) {
    const sorted = [...weights.entries()].sort((a, b) => a[0] - b[0]);
    let cum = 0;
    for (const [bucket, w] of sorted) {
      cum += w;
      if (cum >= totalWeight / 2) {
        bodyFontSize = bucket / 2;
        break;
      }
    }
  }

  // Detect running headers/footers repeated across pages
  const chromeCounts = new Map();
  if (pageLines.length >= 4) {
    for (let p = 0; p < pageLines.length; p++) {
      const lines = pageLines[p];
      const edges = [...lines.slice(0, 2), ...(lines.length > 2 ? lines.slice(-2) : [])];
      const pageKeys = new Set();
      for (const l of edges) {
        const key = l.text.toLowerCase().replace(/\d+/g, "").replace(/[^\p{L}\s]/gu, "").replace(/\s+/g, " ").trim();
        if (key.length >= 2) pageKeys.add(key);
      }
      for (const k of pageKeys) chromeCounts.set(k, (chromeCounts.get(k) || 0) + 1);
    }
  }
  const chromeThreshold = Math.max(3, Math.floor(pageLines.length / 5));
  const runningChrome = new Set([...chromeCounts.entries()].filter(([, c]) => c >= chromeThreshold).map(([k]) => k));

  const isChrome = (l) => {
    if (runningChrome.size === 0) return false;
    if (l.lineIndex >= 2 && l.lineIndex < l.totalLinesOnPage - 2) return false;
    const key = l.text.toLowerCase().replace(/\d+/g, "").replace(/[^\p{L}\s]/gu, "").replace(/\s+/g, " ").trim();
    return runningChrome.has(key);
  };

  const matchExplicitTier = (text, styled) => {
    const lower = text.toLowerCase();
    if (/^(part|book|volume)\s+([0-9]+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten)\b/.test(lower)) return 0;
    if (/^(chapter|unit|module|lesson|appendix)\s+([0-9]+|[a-z]|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b/.test(lower)) return 1;
    if (/^section\s+([0-9]+(\.[0-9]+)*|[ivxlcdm]+)\b/.test(lower)) return 1;
    if (/^(prologue|epilogue|preface|foreword|introduction|conclusion|afterword|acknowledgm?ents?|bibliography|references|glossary|index|abstract|executive\s+summary)$/.test(lower)) return 1;
    if (/^\d{1,2}\.\d{1,2}\.\d{1,2}\.?\s+[A-Za-z]/.test(text)) return 3;
    if (/^\d{1,2}\.\d{1,2}\.?\s+[A-Za-z]/.test(text)) return 2;
    if (styled && /^\d{1,2}\.\s+[A-Z]/.test(text) && text.split(/\s+/).length <= 9 && !text.endsWith(".")) return 1;
    return null;
  };

  const isStandaloneUnit = (t) =>
    /^(part|book|volume|chapter|unit|module|lesson|section|appendix)\s+([0-9]+|[a-z]|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)$/i.test(
      t.replace(/^[\s:.-–—]+|[\s:.-–—]+$/g, "")
    );

  const primary = [];
  const secondary = [];

  for (let p = 0; p < pageLines.length; p++) {
    const lines = pageLines[p];
    for (let i = 0; i < lines.length; i++) {
      const l = lines[i];
      if (isChrome(l)) continue;
      const t = l.text;
      if (t.length < 2 || t.length > 115 || !/\p{L}/u.test(t)) continue;
      if (/^(https?:\/\/|www\.|page\s*\d+|[\-\–—\s]*\d+[\-\–—\s]*$)/i.test(t)) continue;
      const words = t.split(/\s+/).length;
      if (words > 16 || t.endsWith(",") || t.endsWith(";")) continue;

      const ratio = bodyFontSize > 0 && l.fontSize > 0 ? l.fontSize / bodyFontSize : 1.0;
      const explicit = matchExplicitTier(t, ratio >= 1.08 || l.isBold || l.lineIndex <= 2);
      let candidate = null;

      if (explicit !== null) {
        if (!(t.endsWith(".") && words > 10 && ratio < 1.12 && !l.isBold)) {
          candidate = { text: t, pageIndex: p, lineIndex: l.lineIndex, fontSize: l.fontSize, isBold: l.isBold, explicit, secondary: false };
        }
      } else if (bodyFontSize > 0 && ratio >= 1.2 && words <= 14 && t.length <= 100 && !(t.endsWith(".") && words > 8)) {
        candidate = { text: t, pageIndex: p, lineIndex: l.lineIndex, fontSize: l.fontSize, isBold: l.isBold, explicit: null, secondary: false };
      } else if (bodyFontSize > 0 && ratio >= 1.08 && l.isBold && words <= 12 && t.length <= 90 && !t.endsWith(".")) {
        candidate = { text: t, pageIndex: p, lineIndex: l.lineIndex, fontSize: l.fontSize, isBold: l.isBold, explicit: null, secondary: false };
      } else if (bodyFontSize > 0 && l.isBold && ratio >= 0.96 && words <= 10 && t.length <= 75 && !/[.?!:]$/.test(t)) {
        candidate = { text: t, pageIndex: p, lineIndex: l.lineIndex, fontSize: l.fontSize, isBold: l.isBold, explicit: null, secondary: true };
      }

      if (!candidate) continue;

      if (isStandaloneUnit(candidate.text) && i + 1 < lines.length && !isChrome(lines[i + 1])) {
        const nextText = lines[i + 1].text;
        if (nextText.length >= 2 && nextText.length <= 90 && /\p{L}/u.test(nextText) && nextText.split(/\s+/).length <= 12 && !/[,;]$/.test(nextText)) {
          candidate.text = `${candidate.text}: ${nextText}`;
          i += 1;
        }
      }

      if (candidate.secondary) secondary.push(candidate);
      else primary.push(candidate);
    }
  }

  let chosen = [...primary];
  if (chosen.length < Math.max(2, Math.floor(pageLines.length / 15)) && secondary.length > 0 && secondary.length <= Math.max(50, pageLines.length * 2)) {
    chosen.push(...secondary);
    chosen.sort((a, b) => (a.pageIndex !== b.pageIndex ? a.pageIndex - b.pageIndex : a.lineIndex - b.lineIndex));
  }
  if (!chosen.length) return [];

  const distinctSizes = [...new Set(chosen.filter((c) => c.fontSize > 0).map((c) => Math.round(c.fontSize)))].sort((a, b) => b - a);
  const rawDepths = chosen.map((c) => {
    if (c.explicit !== null) return c.explicit;
    const idx = distinctSizes.indexOf(Math.round(c.fontSize));
    return idx >= 0 ? Math.min(idx, 2) : 1;
  });
  const minDepth = Math.min(...rawDepths);

  const seen = new Set();
  const items = [];
  chosen.forEach((c, idx) => {
    const key = `${c.pageIndex}|${normalizeMatch(c.text)}`;
    if (seen.has(key)) return;
    seen.add(key);
    items.push({
      id: `det-${idx}-${c.pageIndex}`,
      title: c.text,
      pageIndex: c.pageIndex,
      depth: clamp(rawDepths[idx] - minDepth, 0, 3)
    });
  });

  return items;
}

// ============================================================
// Speech Synthesis & Natural Voice Management
// ============================================================

function classifyVoice(v) {
  const lowerName = (v.name || "").toLowerCase();
  const baseName = lowerName.replace(/\s*\([^)]*\).*$/, "").trim();
  const lowerURI = (v.voiceURI || "").toLowerCase();

  const isSiriNatural = lowerURI.includes("siri") && lowerURI.includes("natural");
  const isPremium = lowerName.includes("premium") || lowerURI.includes("premium");
  const isEnhanced = lowerName.includes("enhanced") || lowerURI.includes("enhanced");
  const isSiri = lowerName.includes("siri") || lowerURI.includes("siri");

  const isLegacyMacInTalkNovelty =
    lowerURI.includes("speech.synthesis.voice.") && baseName !== "alex";
  const isNovelty =
    !(isSiriNatural || isPremium || isEnhanced || isSiri) &&
    (NOVELTY_VOICE_NAMES.has(lowerName) ||
      NOVELTY_VOICE_NAMES.has(baseName) ||
      lowerURI.includes("eloquence") ||
      isLegacyMacInTalkNovelty);

  let rank = 2;
  let badge = null;
  let natural = false;

  if (isSiriNatural) {
    rank = 5; badge = "Neural"; natural = true;
  } else if (isPremium) {
    rank = 4; badge = "Premium"; natural = true;
  } else if (isSiri || isEnhanced) {
    rank = 3; badge = isSiri ? "Siri" : "Enhanced"; natural = true;
  } else if (isNovelty) {
    rank = 0; badge = null; natural = false;
  } else if (lowerURI.includes("compact")) {
    rank = 1;
  }

  let displayName = v.name;
  if (isSiri && /^voice\s*\d+/i.test(v.name)) {
    const suffix = v.voiceURI.split(".").pop();
    if (suffix && suffix.toLowerCase() !== v.name.toLowerCase()) {
      displayName = isSiriNatural ? `Siri Natural (${suffix})` : `Siri (${suffix})`;
    }
  }

  const userLang = (navigator.language || "en").split("-")[0].toLowerCase();
  const isCurrentLanguage = (v.lang || "").toLowerCase().startsWith(userLang);

  return {
    voice: v,
    uri: v.voiceURI,
    name: v.name,
    displayName,
    lang: v.lang || "",
    rank,
    badge,
    natural,
    isNovelty,
    isCurrentLanguage
  };
}

function loadVoices() {
  if (!("speechSynthesis" in window)) return;
  const raw = window.speechSynthesis.getVoices() || [];
  const classified = raw.map(classifyVoice).sort((a, b) => {
    if (a.isCurrentLanguage !== b.isCurrentLanguage) return a.isCurrentLanguage ? -1 : 1;
    if (a.rank !== b.rank) return b.rank - a.rank;
    if (a.lang !== b.lang) return a.lang.localeCompare(b.lang);
    return a.displayName.localeCompare(b.displayName);
  });

  state.voices = classified;

  if (state.voiceURI && !classified.some((v) => v.uri === state.voiceURI)) {
    state.voiceURI = null;
  }
  if (!state.voiceURI && classified.length > 0) {
    const preferred =
      classified.find((v) => v.isCurrentLanguage && !v.isNovelty) ||
      classified.find((v) => !v.isNovelty) ||
      classified[0];
    state.voiceURI = preferred.uri;
    localStorage.setItem("br.voiceURI", state.voiceURI);
  }

  const selected = classified.find((v) => v.uri === state.voiceURI);
  els.voiceBtnLabel.textContent = selected ? selected.displayName : "Voice";

  if (!els.voiceSheet.classList.contains("hidden")) {
    renderVoiceList();
  }
}

function getSelectedVoiceObject() {
  const match = state.voices.find((v) => v.uri === state.voiceURI);
  return match ? match.voice : null;
}

function previewVoice(voiceURI) {
  if (!("speechSynthesis" in window)) return;
  if (state.previewingVoiceURI === voiceURI) {
    stopVoicePreview();
    return;
  }
  stopSpeech();
  stopVoicePreview();

  const option = state.voices.find((v) => v.uri === voiceURI);
  if (!option) return;

  const utt = new SpeechSynthesisUtterance(
    "Reading books aloud feels calm and effortless when the voice sounds natural."
  );
  utt.voice = option.voice;
  utt.rate = state.rate;
  state.previewingVoiceURI = voiceURI;
  renderVoiceList();

  utt.onend = () => {
    if (state.previewingVoiceURI === voiceURI) {
      state.previewingVoiceURI = null;
      renderVoiceList();
    }
  };
  utt.onerror = utt.onend;
  window.speechSynthesis.speak(utt);
}

function stopVoicePreview() {
  if ("speechSynthesis" in window && state.previewingVoiceURI) {
    window.speechSynthesis.cancel();
  }
  state.previewingVoiceURI = null;
  if (!els.voiceSheet.classList.contains("hidden")) {
    renderVoiceList();
  }
}

async function findNextSpeakable(startPage, startSentenceIdx) {
  let page = clamp(startPage, 0, Math.max(0, state.pageCount - 1));
  let idx = Math.max(0, startSentenceIdx);
  while (page < state.pageCount) {
    const sentences = await getSentencesForPage(page);
    if (idx < sentences.length) {
      return { pageIndex: page, sentenceIndex: idx, sentences };
    }
    page += 1;
    idx = 0;
  }
  return null;
}

const SPEECH_QUEUE_LOOKAHEAD = 18;

// ============================================================
// Background / Lock-Screen Audio Keep-Alive & Media Session
// ============================================================

let bgKeepAliveAudio = null;
let bgKeepAliveUrl = null;
let bgAudioManagedTransition = false;
let mediaSessionInitialized = false;

function createSilentWavUrl(durationSeconds = 2, sampleRate = 8000) {
  const numSamples = sampleRate * durationSeconds;
  const dataBytes = numSamples * 2; // 16-bit mono PCM
  const buffer = new ArrayBuffer(44 + dataBytes);
  const view = new DataView(buffer);
  const writeStr = (offset, str) => {
    for (let i = 0; i < str.length; i++) view.setUint8(offset + i, str.charCodeAt(i));
  };
  writeStr(0, "RIFF");
  view.setUint32(4, 36 + dataBytes, true);
  writeStr(8, "WAVE");
  writeStr(12, "fmt ");
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true); // PCM
  view.setUint16(22, 1, true); // mono
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, sampleRate * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  writeStr(36, "data");
  view.setUint32(40, dataBytes, true);
  return URL.createObjectURL(new Blob([buffer], { type: "audio/wav" }));
}

function ensureBackgroundAudioElement() {
  if (bgKeepAliveAudio) return bgKeepAliveAudio;
  bgKeepAliveUrl = createSilentWavUrl(2, 8000);
  const audio = document.createElement("audio");
  audio.src = bgKeepAliveUrl;
  audio.loop = true;
  audio.preload = "auto";
  audio.muted = false;
  audio.volume = 1.0;
  audio.setAttribute("playsinline", "");
  audio.setAttribute("webkit-playsinline", "");

  audio.addEventListener("pause", () => {
    if (!bgAudioManagedTransition && state.playbackState === "playing") {
      pauseSpeech();
    }
  });
  audio.addEventListener("play", () => {
    if (!bgAudioManagedTransition && state.playbackState === "paused") {
      resumeSpeech();
    }
  });

  bgKeepAliveAudio = audio;
  return audio;
}

function configureWebAudioSession() {
  try {
    if ("audioSession" in navigator && navigator.audioSession) {
      navigator.audioSession.type = "playback";
    }
  } catch { /* unsupported browser */ }
}

function startBackgroundAudio() {
  configureWebAudioSession();
  setupMediaSessionHandlers();
  try {
    const audio = ensureBackgroundAudioElement();
    bgAudioManagedTransition = true;
    const p = audio.play();
    if (p && typeof p.then === "function") {
      p.then(
        () => { bgAudioManagedTransition = false; },
        () => { bgAudioManagedTransition = false; }
      );
    } else {
      bgAudioManagedTransition = false;
    }
  } catch {
    bgAudioManagedTransition = false;
  }
}

function stopBackgroundAudio() {
  if (!bgKeepAliveAudio) return;
  bgAudioManagedTransition = true;
  try {
    bgKeepAliveAudio.pause();
  } catch { /* ignore */ }
  setTimeout(() => { bgAudioManagedTransition = false; }, 0);
}

function setupMediaSessionHandlers() {
  if (mediaSessionInitialized || !("mediaSession" in navigator)) return;
  mediaSessionInitialized = true;
  const handlers = [
    ["play", () => {
      if (state.playbackState === "paused") {
        resumeSpeech();
      } else if (state.playbackState === "stopped" && state.pdfDoc) {
        const book = getSelectedBook();
        const startIdx = book && book.lastPageIndex === state.currentPageIndex ? (book.lastSentenceIndex || 0) : 0;
        playFrom(state.currentPageIndex, startIdx);
      }
    }],
    ["pause", () => pauseSpeech()],
    ["stop", () => stopSpeech()],
    ["previoustrack", () => previousSentence()],
    ["nexttrack", () => nextSentence()],
    ["seekbackward", () => previousSentence()],
    ["seekforward", () => nextSentence()]
  ];
  for (const [action, fn] of handlers) {
    try {
      navigator.mediaSession.setActionHandler(action, fn);
    } catch { /* action unsupported in this browser */ }
  }
}

function getActiveChapterTitle(pageIndex) {
  let title = "";
  for (const item of state.outlineItems) {
    if (item.pageIndex <= pageIndex) title = item.title;
  }
  return title;
}

function updateMediaSession() {
  if (!("mediaSession" in navigator)) return;
  try {
    if (state.playbackState === "stopped") {
      navigator.mediaSession.playbackState = "none";
      return;
    }
    navigator.mediaSession.playbackState = state.playbackState === "playing" ? "playing" : "paused";
    const book = getSelectedBook();
    if (!book || typeof MediaMetadata !== "function") return;
    const chapter = getActiveChapterTitle(state.currentSentencePage);
    const pageLabel = `Page ${state.currentSentencePage + 1} of ${state.pageCount}`;
    const artist = chapter ? `${pageLabel} · ${chapter}` : pageLabel;
    navigator.mediaSession.metadata = new MediaMetadata({
      title: book.title || "Book Reader",
      artist,
      album: "Book Reader",
      artwork: [
        { src: new URL("./icons/icon-192.png", window.location.href).href, sizes: "192x192", type: "image/png" },
        { src: new URL("./icons/icon-512.png", window.location.href).href, sizes: "512x512", type: "image/png" }
      ]
    });
  } catch { /* ignore mediaSession errors */ }
}

function applyActiveSentence(pageIndex, sentenceIndex, pageSentences) {
  const sentence = pageSentences[sentenceIndex];
  if (!sentence) return;

  const pageChanged = state.currentPageIndex !== pageIndex;
  state.currentSentence = sentence;
  state.currentSentencePage = pageIndex;
  state.currentSentenceIndex = sentenceIndex;
  state.currentWordCharIndex = -1;
  state.currentWordLength = 0;

  const book = getSelectedBook();
  if (book) {
    book.lastPageIndex = pageIndex;
    book.lastSentenceIndex = sentenceIndex;
    persistBookProgress(book);
  }

  updateMediaSession();

  if (!document.hidden) {
    if (pageChanged) {
      scrollToPage(pageIndex, true);
    }
    drawActiveSentenceHighlight();
    scrollSentenceIntoView(sentence);
    updateSpeechUI(pageSentences.length);
  }
}

function syncVisualsToCurrentSentence() {
  if (!state.currentSentence) {
    updateSpeechUI();
    return;
  }
  if (state.currentPageIndex !== state.currentSentencePage) {
    scrollToPage(state.currentSentencePage, false);
  }
  drawActiveSentenceHighlight();
  scrollSentenceIntoView(state.currentSentence);
  updateSpeechUI();
}

function enqueueSentenceUtterance(gen, pageIndex, sentenceIndex, pageSentences) {
  const sentence = pageSentences[sentenceIndex];
  if (!sentence || !sentence.text || !sentence.text.trim()) return false;

  const utterance = new SpeechSynthesisUtterance(sentence.text);
  const voiceObj = getSelectedVoiceObject();
  if (voiceObj) utterance.voice = voiceObj;
  utterance.rate = state.rate;

  // Hold strong reference so Safari GC does not drop queued utterances before callbacks fire.
  state.queuedUtterances.add(utterance);

  utterance.onstart = () => {
    if (gen !== state.speechGeneration || state.playbackState !== "playing") return;
    applyActiveSentence(pageIndex, sentenceIndex, pageSentences);
    topUpSpeechQueue(gen);
  };

  utterance.onboundary = (event) => {
    if (gen !== state.speechGeneration || state.playbackState !== "playing") return;
    if (event.name === "word" || typeof event.charIndex === "number") {
      state.currentWordCharIndex = event.charIndex;
      state.currentWordLength = event.charLength || inferWordLength(sentence.text, event.charIndex);
      if (!document.hidden) {
        renderCaptionText();
      }
    }
  };

  utterance.onend = () => {
    state.queuedUtterances.delete(utterance);
    if (gen !== state.speechGeneration || state.playbackState !== "playing") return;
    if (state.queuedUtterances.size === 0) {
      if (state.queueFinishedBook) {
        stopSpeech();
      } else {
        topUpSpeechQueue(gen);
      }
    }
  };

  utterance.onerror = (err) => {
    state.queuedUtterances.delete(utterance);
    if (gen !== state.speechGeneration) return;
    if (err?.error === "canceled" || err?.error === "interrupted") return;
    if (state.queuedUtterances.size === 0 && state.playbackState === "playing") {
      stopSpeech();
    }
  };

  window.speechSynthesis.speak(utterance);
  return true;
}

async function topUpSpeechQueue(gen) {
  if (gen !== state.speechGeneration || state.playbackState !== "playing") return;
  if (state.queueFinishedBook) return;
  if (state.queueFilling) {
    state.queueRefillRequested = true;
    return;
  }

  state.queueFilling = true;
  try {
    while (
      gen === state.speechGeneration &&
      state.playbackState === "playing" &&
      !state.queueFinishedBook &&
      state.queuedUtterances.size < SPEECH_QUEUE_LOOKAHEAD
    ) {
      const target = await findNextSpeakable(state.queueNextPage, state.queueNextSentence);
      if (gen !== state.speechGeneration || state.playbackState !== "playing") return;
      if (!target) {
        state.queueFinishedBook = true;
        break;
      }
      state.queueNextPage = target.pageIndex;
      state.queueNextSentence = target.sentenceIndex + 1;
      enqueueSentenceUtterance(gen, target.pageIndex, target.sentenceIndex, target.sentences);
    }

    // Prefetch the next uncached page so page boundaries remain instant when screen is locked.
    const prefetchPage = state.queueNextPage + 1;
    if (
      gen === state.speechGeneration &&
      state.playbackState === "playing" &&
      prefetchPage < state.pageCount &&
      !state.pageSentenceCache.has(prefetchPage)
    ) {
      getSentencesForPage(prefetchPage).catch(() => {});
    }
  } finally {
    state.queueFilling = false;
    if (state.queueRefillRequested) {
      state.queueRefillRequested = false;
      if (gen === state.speechGeneration && state.playbackState === "playing") {
        topUpSpeechQueue(gen);
      }
    }
  }
}

function playFrom(pageIndex, sentenceIndex = 0) {
  if (!state.pdfDoc || !("speechSynthesis" in window)) return;
  stopVoicePreview();
  startBackgroundAudio();

  // Fast synchronous path so iPhone/iPad Safari preserves the user-gesture audio unlock.
  const cached = state.pageSentenceCache.get(pageIndex);
  if (cached && sentenceIndex >= 0 && sentenceIndex < cached.length) {
    startSpeechQueue(pageIndex, sentenceIndex, cached);
    return;
  }

  // Prime iPhone/iPad Safari SpeechSynthesis synchronously before awaiting PDF text extraction.
  try {
    const primer = new SpeechSynthesisUtterance(" ");
    primer.volume = 0;
    window.speechSynthesis.speak(primer);
  } catch { /* ignore */ }

  findNextSpeakable(pageIndex, sentenceIndex).then((target) => {
    if (!target) {
      stopSpeech();
      alert("No selectable text found from this page onward.");
      return;
    }
    startSpeechQueue(target.pageIndex, target.sentenceIndex, target.sentences);
  });
}

function startSpeechQueue(pageIndex, sentenceIndex, initialPageSentences) {
  state.speechGeneration += 1;
  const gen = state.speechGeneration;

  state.queuedUtterances.clear();
  state.queueFilling = false;
  state.queueRefillRequested = false;
  state.queueFinishedBook = false;

  if (window.speechSynthesis.speaking || window.speechSynthesis.pending) {
    window.speechSynthesis.cancel();
  }

  const firstSentence = initialPageSentences[sentenceIndex];
  if (!firstSentence) {
    stopSpeech();
    return;
  }

  state.playbackState = "playing";
  acquireWakeLock();
  startBackgroundAudio();
  applyActiveSentence(pageIndex, sentenceIndex, initialPageSentences);

  // Synchronously enqueue cached sentences on this page so AVSpeechSynthesizer has a deep buffer immediately.
  let idx = sentenceIndex;
  while (idx < initialPageSentences.length && state.queuedUtterances.size < SPEECH_QUEUE_LOOKAHEAD) {
    enqueueSentenceUtterance(gen, pageIndex, idx, initialPageSentences);
    idx += 1;
  }
  state.queueNextPage = idx < initialPageSentences.length ? pageIndex : pageIndex + 1;
  state.queueNextSentence = idx < initialPageSentences.length ? idx : 0;

  topUpSpeechQueue(gen);
}

function inferWordLength(text, startIdx) {
  const rest = text.slice(startIdx);
  const m = rest.match(/^[\p{L}\p{N}'’-]+/u);
  return m ? m[0].length : 0;
}

function pauseSpeech() {
  if (state.playbackState !== "playing") return;
  state.speechGeneration += 1;
  state.queuedUtterances.clear();
  state.queueFilling = false;
  state.queueRefillRequested = false;
  if ("speechSynthesis" in window) {
    window.speechSynthesis.cancel();
  }
  state.playbackState = "paused";
  releaseWakeLock();
  stopBackgroundAudio();
  updateMediaSession();
  updateSpeechUI();
}

function resumeSpeech() {
  if (state.playbackState !== "paused") return;
  playFrom(state.currentSentencePage, state.currentSentenceIndex);
}

function stopSpeech() {
  state.speechGeneration += 1;
  state.queuedUtterances.clear();
  state.queueFilling = false;
  state.queueRefillRequested = false;
  state.queueFinishedBook = false;
  if ("speechSynthesis" in window) {
    window.speechSynthesis.cancel();
  }
  state.playbackState = "stopped";
  state.currentSentence = null;
  state.currentWordCharIndex = -1;
  state.currentWordLength = 0;
  releaseWakeLock();
  stopBackgroundAudio();
  updateMediaSession();
  clearAllHighlights();
  updateSpeechUI();
}

async function nextSentence() {
  if (!state.pdfDoc) return;
  startBackgroundAudio();
  const pageSentences = await getSentencesForPage(state.currentSentencePage);
  if (state.currentSentenceIndex + 1 < pageSentences.length) {
    startSpeechQueue(state.currentSentencePage, state.currentSentenceIndex + 1, pageSentences);
  } else {
    const next = await findNextSpeakable(state.currentSentencePage + 1, 0);
    if (next) startSpeechQueue(next.pageIndex, next.sentenceIndex, next.sentences);
    else stopSpeech();
  }
}

async function previousSentence() {
  if (!state.pdfDoc) return;
  startBackgroundAudio();
  if (state.currentSentenceIndex > 0) {
    const pageSentences = await getSentencesForPage(state.currentSentencePage);
    startSpeechQueue(state.currentSentencePage, state.currentSentenceIndex - 1, pageSentences);
    return;
  }
  for (let p = state.currentSentencePage - 1; p >= 0; p--) {
    const s = await getSentencesForPage(p);
    if (s.length > 0) {
      startSpeechQueue(p, s.length - 1, s);
      return;
    }
  }
}

function setRate(newRate) {
  const clamped = clamp(Math.round(newRate * 20) / 20, 0.5, 2.5);
  state.rate = clamped;
  localStorage.setItem("br.rate", String(clamped));
  updateSpeedUI();

  // Immediately restart current sentence at the new speed.
  if (state.playbackState === "playing") {
    playFrom(state.currentSentencePage, state.currentSentenceIndex);
  }
}

function setVoice(uri) {
  state.voiceURI = uri;
  localStorage.setItem("br.voiceURI", uri);
  const selected = state.voices.find((v) => v.uri === uri);
  els.voiceBtnLabel.textContent = selected ? selected.displayName : "Voice";

  if (state.playbackState === "playing") {
    playFrom(state.currentSentencePage, state.currentSentenceIndex);
  }
}

function updateSpeechUI(totalInPage = null) {
  const active = state.playbackState !== "stopped";
  const playing = state.playbackState === "playing";
  els.playPauseBtn.textContent = playing ? "⏸" : "▶";
  els.prevSentenceBtn.disabled = !active;
  els.nextSentenceBtn.disabled = !active;
  els.stopSpeechBtn.classList.toggle("hidden", !active);

  if (state.currentSentence) {
    els.captionStrip.classList.remove("hidden");
    els.captionWave.textContent = playing ? "🔊" : "⏸";
    renderCaptionText();
    const total = totalInPage || state.pageSentenceCache.get(state.currentSentencePage)?.length || 1;
    els.captionMeta.textContent = `p.${state.currentSentencePage + 1} · ${state.currentSentenceIndex + 1}/${total}`;
  } else {
    els.captionStrip.classList.add("hidden");
  }
}

function renderCaptionText() {
  const s = state.currentSentence;
  if (!s) return;
  const idx = state.currentWordCharIndex;
  const len = state.currentWordLength;
  if (idx >= 0 && len > 0 && idx < s.text.length) {
    const before = escapeHTML(s.text.slice(0, idx));
    const word = escapeHTML(s.text.slice(idx, idx + len));
    const after = escapeHTML(s.text.slice(idx + len));
    els.captionText.innerHTML = `${before}<mark>${word}</mark>${after}`;
  } else {
    els.captionText.textContent = s.text;
  }
}

function updateSpeedUI() {
  const label = formatSpeed(state.rate);
  els.speedPillBtn.textContent = label;
  els.speedSheetValue.textContent = label;
  els.speedSlider.value = String(state.rate);
  els.speedDownBtn.disabled = state.rate <= 0.51;
  els.speedUpBtn.disabled = state.rate >= 2.49;

  els.speedPresets.innerHTML = "";
  for (const p of SPEED_PRESETS) {
    const btn = document.createElement("button");
    btn.className = `preset-btn${Math.abs(state.rate - p) < 0.025 ? " active" : ""}`;
    btn.textContent = formatSpeed(p);
    btn.addEventListener("click", () => setRate(p));
    els.speedPresets.appendChild(btn);
  }
}

// ============================================================
// Sheet Rendering (Start From, Voices, Contents, Bookmarks)
// ============================================================

async function openStartFromSheet() {
  openSheet(els.startFromSheet);
  els.readFromTopPageBtn.textContent = `⬆️ Start from Top of Page ${state.currentPageIndex + 1}`;
  els.sentencePickerList.innerHTML = `<div style="padding:16px;text-align:center;color:var(--text-secondary);font-size:13px;">Loading sentences…</div>`;

  const sentences = await getSentencesForPage(state.currentPageIndex);
  els.sentencePickerList.innerHTML = "";
  if (sentences.length === 0) {
    els.sentencePickerList.innerHTML = `<div style="padding:16px;text-align:center;color:var(--text-secondary);font-size:13px;">No selectable text found on page ${state.currentPageIndex + 1}.</div>`;
    return;
  }

  for (const s of sentences) {
    const isCurrent = state.currentSentence?.id === s.id;
    const row = document.createElement("button");
    row.className = `list-item-row${isCurrent ? " active" : ""}`;
    row.style.border = "none";
    row.style.background = isCurrent ? "var(--accent-soft)" : "transparent";
    row.style.textAlign = "left";
    row.style.width = "100%";
    row.style.color = isCurrent ? "var(--accent)" : "var(--text-primary)";
    row.innerHTML = `
      <span style="font-size:12px;color:var(--text-secondary);min-width:22px;text-align:right;">${s.sentenceIndex + 1}.</span>
      <span style="font-size:13px;line-height:1.35;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;">${escapeHTML(s.text)}</span>
    `;
    row.addEventListener("click", () => {
      closeAllSheets();
      playFrom(s.pageIndex, s.sentenceIndex);
    });
    els.sentencePickerList.appendChild(row);
  }
}

function renderVoiceList() {
  const showAll = els.allLanguagesToggle.checked;
  const showNovelty = els.noveltyVoicesToggle.checked;
  const query = els.voiceSearchInput.value.trim().toLowerCase();

  let pool = showAll ? state.voices : state.voices.filter((v) => v.isCurrentLanguage);
  if (!pool.length) pool = state.voices;
  if (!showNovelty) {
    const human = pool.filter((v) => !v.isNovelty);
    if (human.length) pool = human;
  }
  if (query) {
    pool = pool.filter(
      (v) =>
        v.displayName.toLowerCase().includes(query) ||
        v.name.toLowerCase().includes(query) ||
        v.lang.toLowerCase().includes(query)
    );
  }

  els.voiceList.innerHTML = "";
  if (els.voiceCountStatus) {
    if (state.voices.length === 0) {
      els.voiceCountStatus.textContent =
        "No voices reported by this browser yet — tap ↻ Refresh or reopen the app.";
    } else {
      const scopeLabel = showAll ? "all languages" : "your language";
      els.voiceCountStatus.textContent =
        `Showing ${pool.length} of ${state.voices.length} browser voices (${scopeLabel}).`;
    }
  }
  if (pool.length === 0) {
    els.voiceList.innerHTML = `<div style="padding:18px;text-align:center;color:var(--text-secondary);font-size:13px;">No matching voices found.</div>`;
    return;
  }

  for (const v of pool) {
    const isSel = v.uri === state.voiceURI;
    const isPrev = v.uri === state.previewingVoiceURI;
    const row = document.createElement("div");
    row.className = `list-item-row${isSel ? " active" : ""}`;
    row.innerHTML = `
      <button class="list-item-main">
        <div style="display:flex;align-items:center;gap:6px;">
          <span style="font-weight:${isSel ? "700" : "500"}">${escapeHTML(v.displayName)}</span>
          ${v.badge ? `<span class="badge">${v.badge}</span>` : ""}
        </div>
        <div class="list-item-sub">${escapeHTML(v.lang)}</div>
      </button>
      <button class="icon-btn compact preview-voice-btn" title="${isPrev ? "Stop Preview" : "Preview Voice"}">${isPrev ? "⏹" : "🔊"}</button>
      ${isSel ? `<span style="color:var(--accent);font-weight:700;">✓</span>` : ""}
    `;
    row.querySelector(".list-item-main").addEventListener("click", () => {
      stopVoicePreview();
      setVoice(v.uri);
      closeAllSheets();
    });
    row.querySelector(".preview-voice-btn").addEventListener("click", (e) => {
      e.stopPropagation();
      previewVoice(v.uri);
    });
    els.voiceList.appendChild(row);
  }
}

function renderContentsPanel() {
  if (state.extractingOutline) {
    els.outlineStatusBar.textContent = "⏳ Extracting Table of Contents & sections…";
    els.outlineSearchInput.classList.add("hidden");
    els.outlineList.innerHTML = "";
    return;
  }

  if (state.outlineItems.length === 0) {
    els.outlineStatusBar.textContent = "";
    els.outlineSearchInput.classList.add("hidden");
    els.outlineList.innerHTML = `<div style="padding:24px;text-align:center;color:var(--text-secondary);font-size:13px;">No embedded outline or detectable chapter headings were found in this PDF.</div>`;
    return;
  }

  const sourceLabels = {
    embedded: `📑 Embedded Table of Contents (${state.outlineItems.length})`,
    tableOfContentsPage: `✨ Auto-extracted from Contents Page (${state.outlineItems.length})`,
    detectedSections: `✨ Auto-detected Sections (${state.outlineItems.length})`
  };
  els.outlineStatusBar.textContent = sourceLabels[state.outlineSource] || "";
  els.outlineSearchInput.classList.toggle("hidden", state.outlineItems.length <= 10);

  const query = els.outlineSearchInput.value.trim().toLowerCase();
  const filtered = query
    ? state.outlineItems.filter((item) => item.title.toLowerCase().includes(query))
    : state.outlineItems;

  let activeId = null;
  for (const item of state.outlineItems) {
    if (item.pageIndex <= state.currentPageIndex) activeId = item.id;
  }

  els.outlineList.innerHTML = "";
  for (const item of filtered) {
    const isActive = item.id === activeId;
    const row = document.createElement("div");
    row.className = `list-item-row${isActive ? " active" : ""}`;
    row.innerHTML = `
      <button class="list-item-main" style="padding-left:${Math.min(item.depth, 3) * 14}px;">
        <div style="font-weight:${isActive || item.depth === 0 ? "600" : "400"}">${escapeHTML(item.title)}</div>
      </button>
      <span style="font-size:12px;color:var(--text-secondary);font-variant-numeric:tabular-nums;">p.${item.pageIndex + 1}</span>
      <button class="icon-btn compact play-section-btn" title="Read Aloud from Here">▶</button>
    `;
    row.querySelector(".list-item-main").addEventListener("click", () => {
      closeAllSheets();
      scrollToPage(item.pageIndex, true);
    });
    row.querySelector(".play-section-btn").addEventListener("click", (e) => {
      e.stopPropagation();
      closeAllSheets();
      scrollToPage(item.pageIndex, true);
      playFrom(item.pageIndex, 0);
    });
    els.outlineList.appendChild(row);
  }
}

function renderBookmarksPanel() {
  const book = getSelectedBook();
  els.bookmarksList.innerHTML = "";
  const bookmarks = book?.bookmarks || [];

  if (bookmarks.length === 0) {
    els.bookmarksList.innerHTML = `<div style="padding:24px;text-align:center;color:var(--text-secondary);font-size:13px;">No bookmarks yet. Tap ☆ in the toolbar or save a note above.</div>`;
    return;
  }

  for (const bm of bookmarks) {
    const row = document.createElement("div");
    row.className = "list-item-row";
    row.innerHTML = `
      <button class="list-item-main">
        <div style="font-weight:600;">${escapeHTML(bm.label || `Page ${bm.pageIndex + 1}`)}</div>
        ${bm.excerpt ? `<div class="list-item-sub" style="display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;">${escapeHTML(bm.excerpt)}</div>` : ""}
      </button>
      <span class="badge">p.${bm.pageIndex + 1}</span>
      <button class="icon-btn compact play-bm-btn" title="Read Aloud from Bookmark">▶</button>
      <button class="icon-btn compact del-bm-btn" title="Delete Bookmark">🗑</button>
    `;
    row.querySelector(".list-item-main").addEventListener("click", () => {
      closeAllSheets();
      scrollToPage(bm.pageIndex, true);
    });
    row.querySelector(".play-bm-btn").addEventListener("click", (e) => {
      e.stopPropagation();
      closeAllSheets();
      scrollToPage(bm.pageIndex, true);
      playFrom(bm.pageIndex, 0);
    });
    row.querySelector(".del-bm-btn").addEventListener("click", async (e) => {
      e.stopPropagation();
      book.bookmarks = book.bookmarks.filter((x) => x.id !== bm.id);
      await persistBookProgress(book);
      updatePageIndicators();
      renderBookmarksPanel();
    });
    els.bookmarksList.appendChild(row);
  }
}

async function getCurrentPageExcerpt() {
  const sentences = await getSentencesForPage(state.currentPageIndex);
  if (!sentences.length) return "";
  const joined = sentences.slice(0, 2).map((s) => s.text).join(" ");
  return joined.length > 100 ? joined.slice(0, 100) + "…" : joined;
}

async function toggleBookmarkOnCurrentPage() {
  const book = getSelectedBook();
  if (!book) return;
  book.bookmarks = book.bookmarks || [];
  const existingIdx = book.bookmarks.findIndex((b) => b.pageIndex === state.currentPageIndex);
  if (existingIdx >= 0) {
    book.bookmarks.splice(existingIdx, 1);
  } else {
    const excerpt = await getCurrentPageExcerpt();
    book.bookmarks.push({
      id: `${Date.now()}-${Math.random()}`,
      pageIndex: state.currentPageIndex,
      label: "",
      excerpt
    });
    book.bookmarks.sort((a, b) => a.pageIndex - b.pageIndex);
  }
  await persistBookProgress(book);
  updatePageIndicators();
}

// ============================================================
// Event Wiring & Startup
// ============================================================

els.toggleSidebarBtn.addEventListener("click", () => {
  if (window.innerWidth <= 900) {
    setSidebarOpen(!els.sidebar.classList.contains("open"));
  } else {
    els.sidebar.classList.toggle("hidden");
    if (state.pdfDoc && state.zoomMode === "fit") applyZoom("fit");
  }
});
els.closeSidebarBtn.addEventListener("click", () => setSidebarOpen(false));
els.sidebarBackdrop.addEventListener("click", () => setSidebarOpen(false));

els.pdfFileInput.addEventListener("change", (e) => {
  importFiles(e.target.files);
  e.target.value = "";
});

// Drag & drop PDF upload
document.addEventListener("dragover", (e) => e.preventDefault());
document.addEventListener("drop", (e) => {
  e.preventDefault();
  if (e.dataTransfer?.files?.length) importFiles(e.dataTransfer.files);
});

els.librarySearchInput.addEventListener("input", renderLibraryList);

// Zoom controls
els.zoomOutBtn.addEventListener("click", zoomOut);
els.zoomInBtn.addEventListener("click", zoomIn);
els.zoomPillBtn.addEventListener("click", () => {
  updateZoomIndicators();
  openSheet(els.zoomSheet);
});
els.zoomSlider.addEventListener("input", (e) => {
  applyZoom("custom", parseFloat(e.target.value));
});

// Page jump controls
els.pagePillBtn.addEventListener("click", () => {
  updatePageIndicators();
  openSheet(els.pageSheet);
});
els.pageJumpGoBtn.addEventListener("click", () => {
  const num = parseInt(els.pageJumpInput.value, 10);
  if (Number.isFinite(num)) {
    scrollToPage(num - 1, true);
    closeAllSheets();
  }
});
els.pageSlider.addEventListener("input", (e) => {
  const num = parseInt(e.target.value, 10);
  els.pageJumpInput.value = String(num);
  scrollToPage(num - 1, false);
});

// Bookmark & Contents
els.bookmarkToggleBtn.addEventListener("click", toggleBookmarkOnCurrentPage);
els.contentsBtn.addEventListener("click", () => {
  renderContentsPanel();
  renderBookmarksPanel();
  openSheet(els.contentsSheet);
});
els.tabContentsBtn.addEventListener("click", () => {
  els.tabContentsBtn.classList.add("active");
  els.tabBookmarksBtn.classList.remove("active");
  els.contentsPanel.classList.remove("hidden");
  els.bookmarksPanel.classList.add("hidden");
  renderContentsPanel();
});
els.tabBookmarksBtn.addEventListener("click", () => {
  els.tabBookmarksBtn.classList.add("active");
  els.tabContentsBtn.classList.remove("active");
  els.bookmarksPanel.classList.remove("hidden");
  els.contentsPanel.classList.add("hidden");
  renderBookmarksPanel();
});
els.outlineSearchInput.addEventListener("input", renderContentsPanel);
els.addBookmarkBtn.addEventListener("click", async () => {
  const book = getSelectedBook();
  if (!book) return;
  const note = els.bookmarkNoteInput.value.trim();
  const excerpt = await getCurrentPageExcerpt();
  book.bookmarks = book.bookmarks || [];
  const existing = book.bookmarks.find((b) => b.pageIndex === state.currentPageIndex);
  if (existing) {
    existing.label = note;
    if (excerpt) existing.excerpt = excerpt;
  } else {
    book.bookmarks.push({ id: `${Date.now()}`, pageIndex: state.currentPageIndex, label: note, excerpt });
    book.bookmarks.sort((a, b) => a.pageIndex - b.pageIndex);
  }
  els.bookmarkNoteInput.value = "";
  await persistBookProgress(book);
  updatePageIndicators();
  renderBookmarksPanel();
});

// Theme controls
els.themeBtn.addEventListener("click", () => openSheet(els.themeSheet));
document.querySelectorAll(".theme-swatch").forEach((btn) => {
  btn.addEventListener("click", () => {
    state.theme = btn.dataset.themeChoice;
    applyTheme();
  });
});
els.darkInvertCheckbox.addEventListener("change", (e) => {
  state.invertDarkPdf = e.target.checked;
  applyTheme();
});

// Speech controls
els.playPauseBtn.addEventListener("click", () => {
  if (state.playbackState === "playing") {
    pauseSpeech();
  } else if (state.playbackState === "paused") {
    resumeSpeech();
  } else {
    const startIdx = state.currentSentencePage === state.currentPageIndex ? state.currentSentenceIndex : 0;
    playFrom(state.currentPageIndex, startIdx);
  }
});
els.prevSentenceBtn.addEventListener("click", previousSentence);
els.nextSentenceBtn.addEventListener("click", nextSentence);
els.stopSpeechBtn.addEventListener("click", stopSpeech);

els.startFromBtn.addEventListener("click", openStartFromSheet);
els.pickOnPdfBtn.addEventListener("click", () => {
  closeAllSheets();
  setPickStartMode(true);
});
els.readFromTopPageBtn.addEventListener("click", () => {
  closeAllSheets();
  playFrom(state.currentPageIndex, 0);
});
els.cancelPickStartBtn.addEventListener("click", () => setPickStartMode(false));

els.speedDownBtn.addEventListener("click", () => setRate(state.rate - 0.1));
els.speedUpBtn.addEventListener("click", () => setRate(state.rate + 0.1));
els.speedPillBtn.addEventListener("click", () => {
  updateSpeedUI();
  openSheet(els.speedSheet);
});
els.speedSlider.addEventListener("input", (e) => setRate(parseFloat(e.target.value)));

els.voiceBtn.addEventListener("click", () => {
  updateVoiceTipUI();
  if (els.voiceTipDetails) {
    els.voiceTipDetails.open = false;
  }
  loadVoices();
  renderVoiceList();
  openSheet(els.voiceSheet);
  requestAnimationFrame(() => {
    const activeRow = els.voiceList.querySelector(".list-item-row.active");
    if (activeRow) activeRow.scrollIntoView({ block: "nearest" });
  });
});
els.refreshVoicesBtn.addEventListener("click", () => {
  if (els.voiceCountStatus) {
    els.voiceCountStatus.textContent = "Refreshing voices from Safari…";
  }
  loadVoices();
  renderVoiceList();
  setTimeout(() => {
    loadVoices();
    renderVoiceList();
  }, 250);
});
els.allLanguagesToggle.addEventListener("change", renderVoiceList);
els.noveltyVoicesToggle.addEventListener("change", renderVoiceList);
els.voiceSearchInput.addEventListener("input", renderVoiceList);

// Folder management & move handlers
if (els.manageFoldersBtn) {
  els.manageFoldersBtn.addEventListener("click", openFoldersSheet);
}

function handleCreateFolderSubmit() {
  if (!els.newFolderNameInput) return;
  const created = createFolder(els.newFolderNameInput.value);
  if (created) {
    els.newFolderNameInput.value = "";
    renderLibraryList();
    renderFoldersManageList();
  }
}

if (els.createFolderBtn) {
  els.createFolderBtn.addEventListener("click", handleCreateFolderSubmit);
}
if (els.newFolderNameInput) {
  els.newFolderNameInput.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      handleCreateFolderSubmit();
    }
  });
}

async function handleQuickCreateAndMove() {
  if (!els.quickNewFolderInput || !state.movingBookId) return;
  const created = createFolder(els.quickNewFolderInput.value);
  if (created) {
    await moveBookToFolder(state.movingBookId, created.id);
    els.quickNewFolderInput.value = "";
    closeAllSheets();
  }
}

if (els.quickCreateMoveBtn) {
  els.quickCreateMoveBtn.addEventListener("click", handleQuickCreateAndMove);
}
if (els.quickNewFolderInput) {
  els.quickNewFolderInput.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      handleQuickCreateAndMove();
    }
  });
}

// Install guide & sheet close handlers
els.installGuideBtn.addEventListener("click", () => {
  setSidebarOpen(false);
  updatePWAStatusUI();
  openSheet(els.installSheet);
});
els.sheetBackdrop.addEventListener("click", closeAllSheets);
document.querySelectorAll(".close-sheet").forEach((btn) => btn.addEventListener("click", closeAllSheets));

// ============================================================
// Screen Wake Lock (keeps iPhone/iPad awake while reading aloud)
// ============================================================

let wakeLockSentinel = null;

async function acquireWakeLock() {
  if (!("wakeLock" in navigator) || wakeLockSentinel) return;
  try {
    wakeLockSentinel = await navigator.wakeLock.request("screen");
    wakeLockSentinel.addEventListener("release", () => {
      wakeLockSentinel = null;
    });
  } catch { /* ignore when unsupported or battery saver blocks it */ }
}

function releaseWakeLock() {
  if (!wakeLockSentinel) return;
  try {
    wakeLockSentinel.release();
  } catch { /* ignore */ }
  wakeLockSentinel = null;
}

document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible" && state.playbackState === "playing") {
    acquireWakeLock();
    syncVisualsToCurrentSentence();
    // If iOS suspended speechSynthesis while locked, automatically resume from our saved sentence.
    if ("speechSynthesis" in window && !window.speechSynthesis.speaking && !window.speechSynthesis.pending && state.currentSentence) {
      playFrom(state.currentSentencePage, state.currentSentenceIndex);
    }
  }
});

// ============================================================
// Offline PWA Service Worker, Persistent Storage & Device Guide
// ============================================================

let swReady = false;

function isStandaloneMode() {
  return (
    window.matchMedia("(display-mode: standalone)").matches ||
    window.navigator.standalone === true
  );
}

function detectAppleDevice() {
  const ua = navigator.userAgent || "";
  if (/iPhone|iPod/i.test(ua)) return "iPhone";
  if (/iPad/i.test(ua) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)) {
    return "iPad";
  }
  return "iPhone & iPad";
}

function updatePWAStatusUI() {
  const standalone = isStandaloneMode();
  const device = detectAppleDevice();
  const online = navigator.onLine;
  const secure = window.isSecureContext;

  if (els.offlineStatusBadge) {
    els.offlineStatusBadge.classList.remove("ready", "warn");
    if (swReady) {
      els.offlineStatusBadge.classList.add("ready");
      els.offlineStatusBadge.textContent = online
        ? "✓ Offline Ready (Works without Wi-Fi)"
        : "✓ Running Offline";
    } else if (!secure) {
      els.offlineStatusBadge.classList.add("warn");
      els.offlineStatusBadge.textContent = "Wi-Fi Mode · Host on HTTPS for Offline";
    } else {
      els.offlineStatusBadge.textContent = "Preparing offline cache…";
    }
  }

  if (els.installGuideBtn) {
    if (standalone) {
      els.installGuideBtn.textContent = swReady
        ? "✅ Installed · Offline Ready"
        : "📱 Installed App Status";
    } else {
      els.installGuideBtn.textContent = `📲 Add to ${device} Home Screen`;
    }
  }

  if (els.installSheetTitle) {
    els.installSheetTitle.textContent = standalone
      ? "Book Reader App Status"
      : `Install on ${device}`;
  }

  if (els.installStatusBanner) {
    els.installStatusBanner.classList.remove("ready", "warn");
    if (standalone && swReady) {
      els.installStatusBanner.classList.add("ready");
      els.installStatusBanner.textContent =
        "Installed as a standalone Home Screen app and cached for 100% offline reading — works even in Airplane Mode and never expires.";
    } else if (swReady) {
      els.installStatusBanner.classList.add("ready");
      els.installStatusBanner.textContent =
        "Offline engine is cached and ready. Follow the steps below in Safari to add Book Reader to your Home Screen.";
    } else if (!secure) {
      els.installStatusBanner.classList.add("warn");
      els.installStatusBanner.textContent =
        "You are connected over local HTTP Wi-Fi. You can add this icon to your Home Screen now, or host the web/ folder on free HTTPS (GitHub Pages, Cloudflare Pages, or Netlify Drop) to unlock 100% offline Airplane Mode support.";
    } else {
      els.installStatusBanner.textContent =
        "Caching app files for offline use… once added to your Home Screen, your books stay stored locally on your device.";
    }
  }

  if (els.installStepsList) {
    const shareLocation =
      device === "iPhone"
        ? "in Safari's <strong>bottom toolbar</strong>"
        : device === "iPad"
          ? "in Safari's <strong>top toolbar</strong>"
          : "in Safari's <strong>bottom bar on iPhone</strong> or <strong>top bar on iPad</strong>";

    els.installStepsList.innerHTML = `
      <li>Open this URL in <strong>Safari</strong> on your ${device}.</li>
      <li>Tap the <strong>Share</strong> button (square with an up arrow) ${shareLocation}.</li>
      <li>Scroll down and tap <strong>Add to Home Screen</strong>, then tap <strong>Add</strong>.</li>
      <li>Launch <strong>Book Reader</strong> from your Home Screen for a fullscreen standalone app — your PDFs, bookmarks, and reading position stay saved privately on your device and never expire.</li>
    `;
  }

  if (els.installOfflineNote) {
    if (!secure) {
      els.installOfflineNote.classList.remove("hidden");
      els.installOfflineNote.innerHTML =
        "<strong>Tip for 100% offline travel reading:</strong> iOS/iPadOS Safari requires <strong>HTTPS</strong> to enable offline caching. Run <code>./scripts/build_pwa.sh</code> on your Mac and drop <code>build/BookReader-PWA</code> onto Netlify Drop, Cloudflare Pages, or GitHub Pages for a free permanent HTTPS link.";
    } else {
      els.installOfflineNote.classList.add("hidden");
    }
  }
}

function updateVoiceTipUI() {
  if (!els.voiceTipBox) return;
  const device = detectAppleDevice();

  if (els.voiceTipSummary) {
    els.voiceTipSummary.textContent =
      device === "iPhone" || device === "iPad"
        ? `✨ How to download more voices on ${device}`
        : "✨ How to download more voices";
  }

  if (device === "iPhone") {
    els.voiceTipBox.innerHTML = `
      <ul class="voice-tip-list">
        <li><strong>Fastest way:</strong> Open <strong>Settings</strong>, pull down to <strong>Search</strong>, type <strong>Voices</strong>, and tap <strong>Voices</strong> under <em>Read &amp; Speak</em> or <em>Spoken Content</em>.</li>
        <li><strong>Manual path:</strong> <strong>Settings → Accessibility → Read &amp; Speak</strong> <em>(iOS 26+)</em> or <strong>Spoken Content</strong> <em>(iOS 18 &amp; earlier)</em> → <strong>Voices</strong> → tap a language (e.g. <strong>English</strong>) → tap a voice (e.g. <em>Samantha</em>, <em>Daniel</em>, <em>Ava</em>, <em>Zoe</em>) → tap the <strong>↓ download icon</strong> next to <strong>Enhanced</strong> or <strong>Premium</strong>.</li>
        <li><strong>After downloading:</strong> Force-close Book Reader (swipe up from the bottom &amp; flick it away) and reopen it so Safari reloads its voice list.</li>
        <li><strong>Why some voices may still be missing:</strong> iOS Safari's Web Speech engine restricts many <strong>Siri</strong> &amp; <strong>Premium</strong> voices to native apps (and <em>Settings → Safari → Advanced → Advanced Tracking and Fingerprinting Protection</em> can limit extra voices). <strong>Enhanced</strong> voices are the most reliable in Safari.</li>
      </ul>
    `;
  } else if (device === "iPad") {
    els.voiceTipBox.innerHTML = `
      <ul class="voice-tip-list">
        <li><strong>Fastest way:</strong> Open <strong>Settings</strong>, tap <strong>Search</strong> at the top of the left sidebar, type <strong>Voices</strong>, and tap <strong>Voices</strong> under <em>Read &amp; Speak</em> or <em>Spoken Content</em>.</li>
        <li><strong>Manual path:</strong> In the left sidebar tap <strong>Accessibility</strong>, then on the right under <em>Vision</em> tap <strong>Read &amp; Speak</strong> <em>(iPadOS 26+)</em> or <strong>Spoken Content</strong> <em>(iPadOS 18 &amp; earlier)</em> → <strong>Voices</strong> → tap a language (e.g. <strong>English</strong>) → tap a voice (e.g. <em>Samantha</em>, <em>Daniel</em>, <em>Ava</em>, <em>Zoe</em>) → tap the <strong>↓ download icon</strong> next to <strong>Enhanced</strong> or <strong>Premium</strong>.</li>
        <li><strong>After downloading:</strong> Force-close Book Reader from the App Switcher and reopen it so Safari reloads its voice list.</li>
        <li><strong>Why some voices may still be missing:</strong> iPadOS Safari's Web Speech engine restricts many <strong>Siri</strong> &amp; <strong>Premium</strong> voices to native apps (and <em>Settings → Safari → Advanced → Advanced Tracking and Fingerprinting Protection</em> can limit extra voices). <strong>Enhanced</strong> voices are the most reliable in Safari.</li>
      </ul>
    `;
  } else {
    els.voiceTipBox.innerHTML = `
      <ul class="voice-tip-list">
        <li><strong>iPhone &amp; iPad:</strong> Open <strong>Settings</strong> → search for <strong>Voices</strong> (or go to <strong>Accessibility → Read &amp; Speak / Spoken Content → Voices</strong>) → tap a language (e.g. <strong>English</strong>) → tap a voice → tap the <strong>↓ download icon</strong> next to <strong>Enhanced</strong> or <strong>Premium</strong>, then force-close &amp; reopen Book Reader.</li>
        <li><strong>Mac:</strong> Open <strong>System Settings → Accessibility → Read &amp; Speak (or Spoken Content) → System Voice → Manage Voices</strong>.</li>
        <li><strong>Safari note:</strong> On iPhone &amp; iPad, Safari limits some <strong>Siri</strong> &amp; <strong>Premium</strong> voices to native apps; <strong>Enhanced</strong> voices are the most reliable in the web app.</li>
      </ul>
    `;
  }
}

async function initPWA() {
  updatePWAStatusUI();
  updateVoiceTipUI();

  if (navigator.storage && typeof navigator.storage.persist === "function") {
    navigator.storage.persist().catch(() => {});
  }

  if ("serviceWorker" in navigator && window.isSecureContext) {
    try {
      const reg = await navigator.serviceWorker.register("./sw.js", {
        scope: "./",
        updateViaCache: "none"
      });
      await navigator.serviceWorker.ready;
      swReady = true;
      updatePWAStatusUI();

      // Trigger background check for app updates on launch when online.
      if (navigator.onLine) {
        reg.update().catch(() => {});
      }
    } catch {
      updatePWAStatusUI();
    }
  }
}

window.addEventListener("online", updatePWAStatusUI);
window.addEventListener("offline", updatePWAStatusUI);
initPWA();

// Initialize voices (iOS Safari loads voices asynchronously)
if ("speechSynthesis" in window) {
  window.speechSynthesis.onvoiceschanged = loadVoices;
  loadVoices();
  setTimeout(loadVoices, 300);
}

applyTheme();
updateSpeedUI();
loadLibrary();
