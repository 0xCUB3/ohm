import Foundation

/// The code editors of a page: Monaco, CodeMirror 5 and 6, and Ace. Each draws only the lines on screen, Monaco in the
/// order it last drew them, so their text comes from the editor's own model, which only the page's scripts reach.
///
/// The scripts here that run among those are Ohm's own and leave nothing behind. What they answer is the page's word for
/// what its editors hold and is only ever shown as that, a numbered line at a time.
public enum PageEditors {
    // MARK: - Static Variables

    /// The page's editors, its frames and shadow roots included, in the same order in every world.
    static let listJSHelper = #"""
        const EDITORS = '.monaco-editor, .cm-editor, .CodeMirror, .ace_editor';
        const DRAWN_LINES = '.view-lines > *, .cm-line, .CodeMirror-line, .ace_text-layer > *';
        const editorOf = (el) => { const at = el?.closest?.(EDITORS); return at?.querySelector('.view-lines, .cm-content, .CodeMirror-code, .ace_text-layer') ? at : null; };
        const isEditorRoot = (el) => el.matches(EDITORS) && editorOf(el) === el;
        const editorsIn = (root, found = []) => {
          for (const el of root.querySelectorAll('*')) {
            if (isEditorRoot(el)) found.push(el);
            if (el.shadowRoot) editorsIn(el.shadowRoot, found);
            let inside = null;
            try { inside = el.tagName === 'IFRAME' ? el.contentDocument : null; } catch (_) {}
            if (inside) editorsIn(inside, found);
          }
          return found;
        };
        """#

    /// `modelOf`, among the page's own scripts: what an editor holds, and how to change it as one step to undo, past the
    /// indenting and closing of brackets that follow a person's typing.
    private static let modelJSHelper = #"""
        const lf = (text) => String(text).replace(/\r\n?/g, '\n');
        const modelOf = (el) => {
          const cm = el.CodeMirror, ace = el.env?.editor;
          if (cm) return {
            text: () => cm.getValue('\n'), language: cm.getMode()?.name, line: cm.getCursor().line + 1, locked: Boolean(cm.getOption('readOnly')),
            put: (text, all) => all ? cm.replaceRange(text, { line: 0, ch: 0 }, { line: cm.lineCount(), ch: 0 }, 'paste') : cm.replaceSelection(text, 'end', 'paste')
          };
          if (ace) return {
            text: () => ace.getValue(), language: ace.session.getMode()?.$id?.split('/').pop(), line: ace.getCursorPosition().row + 1, locked: ace.getReadOnly(),
            put: (text, all) => ace.session.replace(all ? { start: { row: 0, column: 0 }, end: { row: ace.session.getLength(), column: 0 } } : ace.getSelectionRange(), text)
          };
          const content = el.querySelector('.cm-content'), tile = content?.cmTile ?? content?.cmView;
          const view = (tile?.root ?? tile?.rootView)?.view ?? tile?.view;
          if (view) return {
            text: () => view.state.doc.toString(), language: content.dataset.language, line: view.state.doc.lineAt(view.state.selection.main.head).number,
            locked: view.state.readOnly || !content.isContentEditable,
            put: (text, all) => view.dispatch({ ...(all ? { changes: { from: 0, to: view.state.doc.length, insert: text } } : view.state.replaceSelection(text)), userEvent: 'input.paste' })
          };
          const monaco = el.ownerDocument.defaultView.monaco?.editor;
          const editor = monaco?.getEditors?.().find((e) => e.getDomNode() === el);
          const model = editor?.getModel() ?? monaco?.getModels().find((m) => String(m.uri) === el.dataset.uri);
          return model ? {
            text: () => model.getValue(1), language: model.getLanguageId?.() ?? model.getModeId?.(), line: editor?.getPosition()?.lineNumber,
            locked: Boolean(editor?.getRawOptions().readOnly),
            put: (text, all) => {
              const edits = [{ range: all || !editor ? model.getFullModelRange() : editor.getSelection(), text, forceMoveMarkers: true }];
              if (!editor) return model.pushEditOperations([], edits, () => null);
              editor.pushUndoStop(); editor.executeEdits('paste', edits); editor.pushUndoStop();
            }
          } : null;
        };
        """#

    /// Whether the page has an editor whose model may be asked, in the agent's world: never in a document the vault
    /// filled something in.
    public static let mayAskScript = """
        (() => {
        \(listJSHelper)
          return window.__ohmVaultDocumentFilled !== true && !document.querySelector('[data-ohm-vault-filled]') && editorsIn(document).length > 0;
        })()
        """

    /// What each editor holds, in the page's world, for `snapshotScript` and `readableContentScript`.
    public static let readScript = """
        (() => {
        \(listJSHelper)
        \(modelJSHelper)
          return editorsIn(document).map((el) => {
            try {
              const m = modelOf(el), text = lf(m.text());
              return { text: text.slice(0, \(maxChars)), lines: text.split('\\n').length, language: m.language, line: m.line, locked: m.locked };
            } catch (_) { return null; }
          });
        })()
        """

    /// The most of one editor's text an outline or a read holds.
    static let maxChars = 200_000

    /// `heldBy(el)`, in the agent's world: what the editor or text area `el` holds, by the answer `readScript` gave as
    /// `ASKED`, or else its lines on screen by where they lie.
    static let heldJSHelper = #"""

        const asked = new Map();
        if (ASKED.length) { const all = editorsIn(document); if (all.length === ASKED.length) all.forEach((el, i) => asked.set(el, ASKED[i])); }
        const heldBy = (el) => {
          const said = asked.get(el), isArea = el.tagName === 'TEXTAREA';
          if (isArea || typeof said?.text === 'string') {
            const text = (isArea ? el.value : said.text).replace(/\r\n?|[\u2028\u2029]/g, '\n'), rows = text.slice(0, __MAX__).split('\n');
            const total = isArea ? text.split('\n').length : Number(said.lines) || rows.length;
            return { rows: rows.map((row, i) => [i + 1, row]), locked: isArea ? el.readOnly : said.locked === true,
              about: (said?.language ? ' language=' + String(said.language).replace(/[^\w+#.-]/g, '').slice(0, 40) : '') +
                (isArea || Number(said.line) ? ' cursor=' + (isArea ? el.value.slice(0, el.selectionStart).split('\n').length : Number(said.line)) : '') + ' lines=' + total,
              note: text.length > __MAX__ || total > rows.length ? 'Cut inside line ' + rows.length + ' of ' + total + '. browser_evaluate with world "page" can read the rest.' : '' };
          }
          const at = (n) => Math.round(n.getBoundingClientRect().top), numbers = new Map();
          for (const n of el.querySelectorAll('.line-numbers, .cm-lineNumbers .cm-gutterElement, .CodeMirror-linenumber, .ace_gutter-cell')) {
            if (Number(n.textContent) && getComputedStyle(n).visibility !== 'hidden') numbers.set(at(n), Number(n.textContent));
          }
          const rows = [];
          for (const [top, text] of Array.from(el.querySelectorAll(DRAWN_LINES), (n) => [at(n), n.textContent.replace(/\u00a0/g, ' ').replace(/[\u200b\n]/g, '')]).sort((a, b) => a[0] - b[0])) {
            const number = numbers.get(top) ?? numbers.get(top - 1) ?? numbers.get(top + 1);
            // Without a number of its own, it goes on from the line above, which wrapped.
            if (numbers.size && !number && rows.length) rows[rows.length - 1][1] += text;
            else rows.push([number ?? '?', text]);
          }
          return { rows, locked: false, about: '', note: 'Only the lines on screen are known. Scroll the editor for others.' };
        };
        """#.replacingOccurrences(of: "__MAX__", with: "\(maxChars)")

    // MARK: - Actions

    /// Puts `text` in the editor numbered `index` by `editorsIn`, in the page's world: in place of all it holds, or of
    /// what is selected. Answers whether its model was there to ask, and what went wrong if anything did.
    public static func writeScript(_ text: String, at index: Int, replacingAll: Bool) -> String {
        """
        (() => {
        \(listJSHelper)
        \(modelJSHelper)
          const el = editorsIn(document)[\(index)], ALL = \(replacingAll), TEXT = lf(\(ProbeScript.encodeJSONString(text)));
          let model = null;
          try { model = el && modelOf(el); } catch (_) {}
          if (!model) return { asked: false };
          if (model.locked) return { asked: true, error: 'The editor is read-only.' };
          try { model.put(TEXT, ALL); } catch (e) { return { asked: true, error: 'The editor refused the text: ' + e }; }
          const now = lf(model.text());
          return { asked: true, error: (ALL ? now === TEXT : now.includes(TEXT)) ? null : 'The editor changed the text as it took it. Read it again.' };
        })()
        """
    }
}
