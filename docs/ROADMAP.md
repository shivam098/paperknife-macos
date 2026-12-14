# PaperKnife for Mac — roadmap

## Done in 0.5.1

- A Swift package with the engine of PaperKnife for Windows, ported line by line, which passes
  every case of the shared conformance corpus.
- The app: open PDFs (also password-protected ones), select text by clicking it, edit or delete
  it with verification and a clear reason when an edit is refused, rotate, delete and add pages,
  undo and redo, Save As.
- A universal app for Apple silicon and Intel, packed as a disk image and a ZIP by CI from a tag.

## Done since 0.5.1

- Edit text inside form XObjects (blocks of content a page draws as a whole, which some PDFs put
  whole pages in): the block is moved onto the page first, checked to leave the page exactly as
  it looked, as in PaperKnife for Windows. Still to do: blocks with transparency groups, layers
  (optional content) or accessibility tags, and encrypted files.

## Next

- Developer ID signing and notarization, so macOS opens the app without a warning, and the App
  Sandbox without the network entitlement, so macOS itself keeps PaperKnife offline.
- A thumbnail sidebar with drag to reorder; extract, merge and split, including dragging pages
  between documents.

## Later

- Highlights, notes, shapes and form filling.
- Compress, images to PDF and PDF to images; import from a scanner or iPhone with Continuity
  Camera.
- Make scanned pages searchable with the Vision framework, on the device.
- The Mac App Store, alongside the download.