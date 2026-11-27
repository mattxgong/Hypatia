# Troubleshooting

Common issues and solutions when running Hypatia.

---

## ffmpeg not found

**Symptom**: Video/audio uploads fail with "ffmpeg not found" or files stay in "processing" status indefinitely.

**Solution**: Install ffmpeg and make sure it's on your PATH.

- **Windows**: `winget install ffmpeg` or download from [ffmpeg.org](https://ffmpeg.org/download.html) and add the `bin/` directory to your system PATH.
- **macOS**: `brew install ffmpeg`
- **Linux**: `sudo apt install ffmpeg` (Ubuntu/Debian) or `sudo dnf install ffmpeg` (Fedora)

Verify with `ffmpeg -version`. Restart the backend after installing.

---

## Upload rejected because a file already exists

**Symptom**: Uploading a file fails with "A file named ... already exists in this class."

**Solution**: File names are unique within a Class. Rename the file before uploading it, or remove the existing source first (for example with `/remove <filename>` in chat). Other files in the same upload are not stored, so upload them again after resolving the conflict.

---

## Desktop app reinstalls backend dependencies after an update

**Symptom**: After installing a newer build, the first launch shows "Installing backend dependencies from requirements.lock".

**Cause**: The app reinstalls whenever the packaged `backend/requirements.lock` differs from the lock it last installed into its Python environment. That environment is `backend-venv` in the app's per-user support directory, or `backend/.venv` in a development checkout. This keeps the environment matched to the build. The install requires network access; if it fails, check your connection and relaunch.

---

## LLM API key invalid or expired

**Symptom**: Chat commands return errors like "Authentication failed" or "Invalid API key". The error response includes `code: "LLM_AUTH_FAILED"`.

**Solution**:

1. Open **Settings** (gear icon in the sidebar).
2. Select your LLM provider and re-enter your API key.
3. The app validates the key on entry — look for a green check or error message.

If using environment variables, check your `backend/.env` file:

```bash
# Anthropic
HYPATIA_ANTHROPIC_API_KEY=sk-ant-api03-...

# OpenAI
HYPATIA_OPENAI_API_KEY=sk-...
```

Restart the backend after changing `.env` values.

---

## Port 8000 already in use

**Symptom**: Backend fails to start with `[Errno 10048]` (Windows) or `[Errno 98] Address already in use` (Linux/macOS).

**Solution**: Another process is using port 8000. Either stop the other process or change the port.

Find the conflicting process:

```bash
# Windows
netstat -ano | findstr :8000

# macOS/Linux
lsof -i :8000
```

To use a different port, start the backend manually:

```bash
cd backend
.venv/Scripts/python.exe -m uvicorn app.main:app --port 8001   # Windows
.venv/bin/python -m uvicorn app.main:app --port 8001            # macOS/Linux
```

Note: the Flutter app's `BackendLauncher` uses port 8000 by default. If you change the port, update `HYPATIA_PORT` in your `.env` or launch the backend separately with `run_dev.sh`.

---

## Database locked

**Symptom**: API requests fail with `database is locked` errors. The error response includes `code: "DB_LOCKED"`.

**Cause**: SQLite allows only one writer at a time. This typically happens when:
- Multiple instances of the app are running against the same data directory.
- A previous backend process didn't shut down cleanly.

**Solution**:

1. Make sure only one instance of Hypatia is running. Check for stale backend processes:
   ```bash
   # Windows
   tasklist | findstr uvicorn

   # macOS/Linux
   ps aux | grep uvicorn
   ```

2. Kill any stale processes, then restart the app.

3. If the issue persists, the database WAL file may be corrupted. Back up your data directory, then try:
   ```bash
   cd ~/.hypatia/data
   sqlite3 hypatia.db "PRAGMA wal_checkpoint(TRUNCATE);"
   ```

---

## Copilot CLI not installed

**Symptom**: With the `copilot` provider selected, requests fail with errors about missing the GitHub Copilot CLI.

**Solution**: Either install the Copilot CLI or switch to a different provider.

**Switch provider** (recommended for most users):

1. Open **Settings** in the app, or set in `backend/.env`:
   ```bash
   HYPATIA_LLM_PROVIDER=anthropic   # or openai
   HYPATIA_ANTHROPIC_API_KEY=sk-ant-...
   ```

2. Restart the backend.

**Install Copilot CLI** (if you have a GitHub Copilot subscription):

Follow the [GitHub Copilot CLI docs](https://docs.github.com/en/copilot/using-github-copilot/using-github-copilot-in-the-command-line) to install and authenticate.

---

## Video transcription is slow

**Symptom**: Video/audio files take a very long time to process.

**Cause**: The default Whisper model (`base`) runs on CPU, which is slow for long recordings.

**Solution**:

- **Use a smaller model**: Set `HYPATIA_WHISPER_MODEL_SIZE=tiny` in `.env` for faster (less accurate) transcription.
- **Use GPU acceleration**: If you have an NVIDIA GPU with CUDA:
  ```bash
  HYPATIA_WHISPER_DEVICE=cuda
  ```
- For very long recordings (2+ hours), processing may take 10-30 minutes even with GPU. The task indicator in the sidebar shows progress.

---

## Backend won't start (missing dependencies)

**Symptom**: Import errors or module-not-found errors when starting the backend.

**Solution**: Re-run setup to reinstall dependencies:

```bash
cd backend
pip install -e ".[dev]"
```

Or run the full setup script:

```bash
scripts/setup.sh
```

If you see errors about `aiosqlite` or `sqlalchemy`, ensure you're using the virtual environment:

```bash
# Windows
backend\.venv\Scripts\activate

# macOS/Linux
source backend/.venv/bin/activate
```

---

## Windows build fails with `Cannot open include file: 'atlstr.h'`

**Symptom**: `flutter run` or `scripts/run_dev.sh` fails compiling
`flutter_secure_storage_windows_plugin.cpp` with error C1083 for `atlstr.h`.

**Cause**: The `flutter_secure_storage` Windows plugin uses ATL, which
Visual Studio's "Desktop development with C++" workload doesn't install by
default.

**Solution**: Open Visual Studio Installer, choose **Modify**, and on the
**Individual components** tab add **C++ ATL for latest v14x build tools
(x86 & x64)**. Then clear the stale build and run again:

```bash
cd frontend
flutter clean
flutter run -d windows
```

---

## Android build fails with `Read timed out`

**Symptom**: `flutter build apk` runs for a long time, then fails with
`Could not download ... Read timed out`, usually for Flutter's engine jars
(`io.flutter:arm64_v8a_debug` and the like) from `storage.googleapis.com`.

**Cause**: The first build after a Flutter or Android Gradle Plugin upgrade
downloads a few hundred MB. Gradle gives up on a download that stalls for
about 30 seconds, which a slow or unsteady connection hits.

**Solution**: Run the build again. Flutter retries once by itself, and what
finished downloading is cached, so each attempt gets further. On a slow
connection, give Gradle longer in your own `~/.gradle/gradle.properties`
(not the project's):

```properties
systemProp.org.gradle.internal.http.socketTimeout=300000
systemProp.org.gradle.internal.http.connectionTimeout=300000
```

---

## Wiki pages are empty after upload

**Symptom**: Files upload successfully but no wiki pages are generated.

**Cause**: Wiki generation requires a working LLM provider. If the provider is misconfigured, file conversion succeeds but wiki page creation fails silently.

**Solution**:

1. Check that your LLM provider is configured correctly (see "LLM API key invalid" above).
2. Check the backend logs at `~/.hypatia/logs/hypatia.log` for LLM-related errors.
3. Try running `/rebuild` in the chat panel to regenerate wiki pages from existing sources.

---

## "No text could be read from this image"

**Symptom**: A photo or image upload shows this error, and nothing is added to the wiki.

**Cause**: Hypatia reads the text in images with local OCR (RapidOCR). It found no text it
was confident about: the photo is blurred, too dark, or has no text (a diagram, say).
Printed text and neat handwriting in good light read best; cursive reads with some
mistakes.

**Solution**: Take the photo again closer, in better light and in focus, then delete the
failed upload and add the new one. A scanned PDF works the same way: pages without a text
layer are read by OCR, and the converted text marks them. If the error instead says OCR
isn't installed, reinstall the backend's packages (see "Backend won't start" below).

---

## "No flashcards could be generated" or an empty quiz

**Symptom**: Creating a deck or quiz fails with "No flashcards could be generated from the selected wiki pages" (or "No quiz questions ...").

**Cause**: Study material is built from wiki pages, not raw uploads. Offline generation needs concept or entity pages with a definition or opening paragraph, tables, or bold terms. Source summaries, the index, and the log produce few or no cards. A topic search with no matching pages, or a source file that no wiki page cites yet, also gives an empty scope. Offline multiple choice needs at least four cards from four different pages, and matching needs four cards with short answers.

**Solution**:

1. Wait until uploads finish ingesting and the wiki tree shows concept pages.
2. Widen the scope to **Whole class**, or use a broader topic.
3. Use **AI** or **Hybrid** if a model is configured; they write questions from any page content.
4. For quizzes, add more question types so others can make up for types the pages can't supply.

---

## AI and Hybrid are greyed out when creating study material

**Symptom**: The Create study material dialog only allows **Offline**, or `/flashcards` and `/quiz` reply that they were "built offline".

**Cause**: The app could not reach the configured LLM provider. Offline generation is always available.

**Solution**: Check the provider status in the sidebar and re-test the connection (see "LLM API key invalid" above). The dialog re-checks when the provider settings change; chat commands re-check at most every 30 seconds.

---

## AI study generation failed or disappeared

**Symptom**: A job in the Study tab shows an error, or "Lost track of this job; the backend may have restarted."

**Cause**: AI generation runs as a background task. It fails when every batch of pages fails at the LLM (rate limits, timeouts, context-size errors with small local models) or when no generated item cited a page. Tasks are kept in memory, so a backend restart forgets running jobs; nothing partial is saved.

**Solution**: Dismiss the job and try again, with a narrower scope or fewer cards for small local models. The backend log has the per-batch errors (`study_llm_batch_failed`).

---

## Short answers say "Check yourself" instead of a grade

**Symptom**: After submitting a quiz, short answers show **Check yourself** with the model answer.

**Cause**: The quiz was created with AI grading turned off, or the LLM could not be reached or returned no score while grading.

**Solution**: Compare your answer with the model answer and choose **I got it right** or **I got it wrong**; the score updates. To get AI grading on later quizzes, keep **Grade short answers with AI** on when creating them and check the provider connection.

---

## Cards or questions marked out of date

**Symptom**: A deck or quiz shows the out-of-date icon, or a card shows "The wiki page behind this card has changed."

**Cause**: The wiki page a card or question came from was edited, re-ingested, rebuilt, or removed after it was generated. Changes to page metadata alone do not count.

**Solution**: In a deck, use **Update from wiki** to re-extract offline cards (review history is kept when the question still exists). AI-written and your own cards stay flagged: choose **Keep**, **Edit**, or **Delete** on each. For quizzes, create a new quiz.

---

## Importing an exported deck into Anki

**Symptom**: Anki shows the header lines as cards, or cloze cards import as plain text.

**Solution**: Export with **Export for Anki** (not CSV) and import the `.anki.txt` file through **File > Import** in Anki 2.1.55 or later, which reads the file's header lines to pick the Basic and Cloze note types. The CSV export is meant for Quizlet and other tools that take plain front/back columns.

---

## Phone can't connect with remote access on

**Symptom**: Remote access is on, but a paired phone can't reach the desktop, or Windows asked whether to allow Python through the firewall.

**Cause**: Remote access listens for phones on port 8765 on every network interface. The first time, Windows Defender Firewall asks whether to allow that. A blocked prompt, or a network marked **Public**, keeps phones out.

**Solution**: Allow it on **Private networks** only. Never allow it on public networks such as café or campus Wi-Fi; use Tailscale there instead. If you dismissed the prompt, allow Python in **Windows Security > Firewall & network protection > Allow an app through firewall**, for Private networks only. Mark your home network as Private in its Wi-Fi properties. The phone and the computer must be on the same network, or on the same tailnet with the Tailscale app connected on the phone. If another program uses port 8765, the backend won't start with remote access on; free the port or turn remote access off.

**After the computer changes networks**: the phone first tries the addresses it knows, then looks for the computer on its current network (mDNS, `_hypatia._tcp`) and connects if the certificate matches the one it paired with. Some networks block that (many campus and office networks, and guest Wi-Fi), and so does a firewall that blocks UDP port 5353 for Python. Then use Tailscale, or tap **Pair again** on the phone. Every connection also teaches the phone the computer's current addresses, so turning Tailscale on later needs no new pairing.

---

## Hypatia keeps running after closing the window

**Symptom**: Closing the window doesn't quit Hypatia, or you can't find the window again.

**Cause**: While remote access is on, closing the window keeps Hypatia running so paired phones stay connected. On Windows and macOS it goes to the system tray (menu bar); on Linux the window minimizes instead, because GNOME shows no tray icons without the AppIndicator extension.

**Solution**: Click the Hypatia tray icon to open it, or right-click it and choose **Quit Hypatia**. On Linux, restore it from the taskbar or dock; to see the tray icon on GNOME, install the "AppIndicator and KStatusNotifierItem Support" extension. To make closing quit again, turn remote access off. If Linux reports a missing `libayatana-appindicator3` library at startup, install `libayatana-appindicator3-1` (see the README).

---

## Logs location

Backend logs are written to `~/.hypatia/logs/hypatia.log` (rotating, JSON-structured). Override with `HYPATIA_LOGS_DIR` in `.env`.

To watch logs in real time:

```bash
# Windows PowerShell
Get-Content -Wait ~/.hypatia/logs/hypatia.log

# macOS/Linux
tail -f ~/.hypatia/logs/hypatia.log
```
