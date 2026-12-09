// mdPreview page script.
//
// The page is a fixed shell; the app fills #doc with chunks through window.mdp and this script
// reports clicks, keys and the scroll position back through the `mdp` message handler. Document
// content is untrusted: it never runs script (the Content Security Policy allows only the app's
// own files) and it cannot shadow anything used here, because every shell element and the message
// handler are captured once, now, before any content exists, and every query for content is made
// under the document container.
//
// Positions in the DOM are relative to their chunk: `data-l` (line), `data-t` (task) and `data-h`
// (heading). Absolute numbers are the chunk's metadata plus the relative value and are never
// written into the DOM. A chunk element itself stands at its chunk's line.
(() => {
    'use strict';

    const docElement = document.getElementById('doc');
    const themeLink = document.getElementById('mdp-theme');
    const noticeElement = document.getElementById('mdp-notice');
    const remoteBar = document.getElementById('mdp-remote-images');
    const handler = window.webkit.messageHandlers.mdp;

    /**
     * Shows `text` in one of the app's own bars as generated content (`content: attr(data-text)`
     * in base.css) rather than as text in the page: WebKit's find does not search generated
     * content, so Find (and the app's count of matches) never lands on the app's own words.
     * VoiceOver still reads it.
     */
    const showBarText = (element, text) => {
        if (text) element.setAttribute('data-text', text);
        else element.removeAttribute('data-text');
    };

    // Neither the bar's words nor the notice is a live region: the app announces each change
    // itself (DocumentPage.showNotice, setRemoteImageNotice), so VoiceOver hears it once.
    const remoteText = document.createElement('span');
    const remoteButton = document.createElement('button');
    remoteButton.type = 'button';
    showBarText(remoteButton, 'Load Remote Images');
    remoteButton.setAttribute('aria-label', 'Load Remote Images');
    remoteBar.append(remoteText, remoteButton);

    const post = (message) => handler.postMessage(message);

    // ---------- Chunks and positions ----------

    /** The chunk elements, in order, and each one's index. */
    let chunks = [];
    let chunkIndex = new Map();
    /** Per chunk: its source line, first task index and first heading index. */
    let lines = [];
    let firstTasks = [];
    let firstHeadings = [];
    /** The revision of the last patch applied, sent back with each toggle. */
    let revision = 0;

    const postToggle = (box) => post({ type: 'toggle', task: taskOf(box), revision });

    const relative = (element, name) => {
        const value = Number(element.getAttribute(name));
        return Number.isSafeInteger(value) ? value : 0;
    };

    /** The chunk element containing `node`, or null if it is not document content. */
    const chunkOf = (node) => {
        let element = node instanceof Element ? node : node && node.parentElement;
        while (element && element.parentElement !== docElement) element = element.parentElement;
        return element && chunkIndex.has(element) ? element : null;
    };

    const indexOfChunk = (node) => {
        const chunk = chunkOf(node);
        return chunk ? chunkIndex.get(chunk) : -1;
    };

    const lineOf = (element) => {
        const i = indexOfChunk(element);
        if (i < 0) return null;
        return element === chunks[i] ? lines[i] : lines[i] + relative(element, 'data-l');
    };

    const taskOf = (box) => {
        const i = indexOfChunk(box);
        return i < 0 ? null : firstTasks[i] + relative(box, 'data-t');
    };

    const headingOf = (element) => {
        const i = indexOfChunk(element);
        return i < 0 ? null : firstHeadings[i] + relative(element, 'data-h');
    };

    /** The last index `i` with `values[i] <= target` in a non-decreasing array, or -1. */
    const lastAtOrBelow = (values, target) => {
        let low = 0;
        let high = values.length;
        while (low < high) {
            const mid = (low + high) >> 1;
            if (values[mid] <= target) low = mid + 1; else high = mid;
        }
        return low - 1;
    };

    const isRendered = (element) => element.getClientRects().length > 0;

    /** The top of an element, or of its nearest rendered ancestor when it is not rendered. */
    const topOf = (element) => {
        let current = element;
        while (current && current !== docElement && !isRendered(current)) current = current.parentElement;
        return (current || element).getBoundingClientRect().top;
    };

    /**
     * Per chunk, its positioned elements in document order, listed once: a chunk's elements never
     * change (a patch replaces whole chunks; setChecked changes only a box's state).
     */
    const positionedByChunk = new WeakMap();
    const positionedIn = (chunk) => {
        let list = positionedByChunk.get(chunk);
        if (!list) {
            list = Array.from(chunk.querySelectorAll('[data-l]'));
            positionedByChunk.set(chunk, list);
        }
        return list;
    };

    /**
     * The element at the top of the view: within the first chunk whose bottom is below the top,
     * the last rendered positioned element (by document order) whose top is at or above it, or the
     * chunk itself when nothing in it has reached the top yet. Offset is how far it is scrolled past.
     * Within a chunk, tops do not decrease in document order (an element not rendered counts as its
     * nearest rendered ancestor), so the element is found by halving, not by measuring each one.
     */
    const anchorAtTop = () => {
        if (chunks.length === 0) return null;
        let low = 0;
        let high = chunks.length;
        while (low < high) {
            const mid = (low + high) >> 1;
            if (chunks[mid].getBoundingClientRect().bottom > 0) high = mid; else low = mid + 1;
        }
        const chunk = chunks[Math.min(low, chunks.length - 1)];
        const elements = positionedIn(chunk);
        low = 0;
        high = elements.length;
        while (low < high) {
            const mid = (low + high) >> 1;
            if (topOf(elements[mid]) <= 0) low = mid + 1; else high = mid;
        }
        let i = low - 1;
        while (i >= 0 && !isRendered(elements[i])) i -= 1;
        const best = i >= 0 ? elements[i] : chunk;
        return { element: best, line: lineOf(best), offset: -best.getBoundingClientRect().top };
    };

    /** The element with the greatest line not above `line` (the first chunk when none is). */
    const elementForLine = (line) => {
        if (chunks.length === 0) return null;
        const i = Math.max(0, lastAtOrBelow(lines, line));
        const chunk = chunks[i];
        let best = chunk;
        let bestLine = lines[i];
        for (const element of chunk.querySelectorAll('[data-l]')) {
            if (!isRendered(element)) continue;
            const elementLine = lines[i] + relative(element, 'data-l');
            if (elementLine <= line && elementLine >= bestLine) { best = element; bestLine = elementLine; }
        }
        return best;
    };

    /**
     * The scroll position the page last put itself at. A scroll event finding the page anywhere else
     * comes from a scroll the page did not make: the reader's (or the app's, on the reader's behalf).
     */
    let placedY = 0;
    const notePlaced = () => { placedY = window.scrollY; };

    /** Scrolls so `element`'s top sits `offset` points above the top of the view. */
    const placeAt = (element, offset) => {
        const delta = element.getBoundingClientRect().top + offset;
        if (delta !== 0) window.scrollTo({ left: window.scrollX, top: window.scrollY + delta, behavior: 'instant' });
        notePlaced();
    };

    // ---------- The place to keep while the theme loads ----------

    // The theme stylesheet loads asynchronously. Until it has, the page is laid out with base.css's
    // fallbacks, and it reflows when the sheet arrives (or, if it fails, when the previous theme's
    // sheet is dropped). So whatever place the page means to show while a theme is loading is
    // remembered, kept in step with patches and with the reader's own scrolling, and placed again
    // once the link's load or error fires, or after `mdp.themeWaitLimit` (two seconds) if neither
    // does: a sheet that never arrives must not hold the place for ever, pulling the page back to it
    // on every patch.
    // A place is `{ element, line, offset }` (element may be null) or `{ heading, index }`.
    let themeWaitLimit = 2000;
    let themeLoading = false;
    let intended = null;
    let themeTimer = null;

    /** Places `place` now. */
    const placeIntended = (place) => {
        if (place.heading !== undefined) {
            const heading = place.heading.isConnected
                ? place.heading : findInChunks(firstHeadings, 'data-h', place.index);
            if (heading) heading.scrollIntoView({ block: 'start', behavior: 'instant' });
            notePlaced();
            return;
        }
        const element = place.element && place.element.isConnected ? place.element : elementForLine(place.line);
        if (element) placeAt(element, place.offset);
    };

    /**
     * While a theme loads, takes a scroll the page did not make as the reader's new place to keep.
     * One exception: when the page gets shorter (base.css's fallbacks can make it so), the scroll
     * position is clamped to the new bottom. That moves it up to exactly the bottom, which a reader
     * scrolling up from where the page was placed cannot do, so it is not taken for the reader.
     * Called from the scroll event and before a patch is placed, since a patch can land between a
     * reader's scroll and its event.
     *
     * Returns whether the scroll is the reader's: not when the page stands where it last put itself
     * (`placedY`), nor, while a theme loads, for that clamp. The scroll event reports by this same
     * judgement, so what is kept and what is reported agree.
     */
    const adoptReadersScroll = () => {
        const y = window.scrollY;
        if (Math.abs(y - placedY) < 1) return false;
        if (!themeLoading) return true;
        const bottom = document.documentElement.scrollHeight - window.innerHeight;
        const readers = !(y < placedY && y >= bottom - 1);
        if (readers) intended = anchorAtTop();
        placedY = y;
        return readers;
    };

    /** Remembers `place` as the one to show once the theme has loaded, if one is loading. */
    const rememberWhileThemeLoads = (place) => {
        if (themeLoading) intended = place;
    };

    const themeSettled = () => {
        if (!themeLoading) return;
        themeLoading = false;
        clearTimeout(themeTimer);
        themeTimer = null;
        const place = intended;
        intended = null;
        if (place) placeIntended(place);
        // Placing may not scroll at all, and a page off screen gets no scroll events: report here.
        reportScroll();
    };

    // A sheet that arrives (or fails) after the page stopped waiting still reflows the page without
    // scrolling it, so the place at the top has changed: report it either way.
    const themeArrived = () => {
        if (themeLoading) themeSettled(); else reportScroll();
    };
    themeLink.addEventListener('load', themeArrived);
    themeLink.addEventListener('error', themeArrived);

    let headingElements = [];

    /** The index of the last heading at or above the top of the view, or null. */
    const headingAtTop = () => {
        // A heading scrolled to sits the page's scroll padding plus its own scroll margin below the
        // top, give or take the rounding of the scroll position; that still counts as at the top.
        const padding = parseFloat(getComputedStyle(document.documentElement).scrollPaddingTop) || 0;
        let low = 0;
        let high = headingElements.length;
        while (low < high) {
            const mid = (low + high) >> 1;
            const heading = headingElements[mid];
            const margin = parseFloat(getComputedStyle(heading).scrollMarginTop) || 0;
            if (topOf(heading) <= padding + margin + 2) low = mid + 1; else high = mid;
        }
        return low === 0 ? null : headingOf(headingElements[low - 1]);
    };

    /**
     * `byPage` says whether the page made the scroll it reports (one of the app's moves, a restore, a
     * placement after a patch or a theme settling) rather than the reader. Every report but the scroll
     * event's comes from the page's own work; the scroll event's is judged by `adoptReadersScroll`.
     */
    const reportScroll = (byPage = true) => {
        const anchor = anchorAtTop();
        post({
            type: 'scroll',
            line: anchor ? anchor.line : 0,
            offset: anchor ? anchor.offset : 0,
            heading: headingAtTop(),
            byPage,
        });
    };

    // Scroll events are dispatched at most once per rendering update, so a report per event is at
    // most one per frame; no frame callback is needed, which also keeps reports flowing while the
    // page is not on screen and frames are not produced. A scroll the page did not make while a
    // theme loads is the reader moving on: that becomes the place to show once it has loaded.
    window.addEventListener('scroll', () => {
        const byPage = !adoptReadersScroll();
        forgetPointer();
        reportScroll(byPage);
    }, { passive: true });

    // ---------- Stops and focus ----------

    const isTaskBox = (element) =>
        element instanceof HTMLInputElement && element.type === 'checkbox' && chunkOf(element) !== null;

    const focusable = (element) => isRendered(element) && !element.disabled;

    const stopList = (wide) => {
        const selector = wide ? '[data-stop], a[href], .copy, summary' : '[data-stop]';
        const list = Array.from(docElement.querySelectorAll(selector)).filter(focusable);
        if (wide && !remoteBar.hidden) list.unshift(remoteButton);
        return list;
    };

    /** What a focused stop is, so the same stop can be found after a patch. */
    const stopIdentity = (element) => {
        if (!element || !element.hasAttribute('data-stop') || chunkOf(element) === null) return null;
        if (element.hasAttribute('data-h')) return { kind: 'h', index: headingOf(element) };
        if (element.hasAttribute('data-t')) return { kind: 't', index: taskOf(element) };
        return null;
    };

    const findInChunks = (starts, attribute, index) => {
        const i = lastAtOrBelow(starts, index);
        if (i < 0) return null;
        const wanted = String(index - starts[i]);
        for (const element of chunks[i].querySelectorAll('[' + attribute + ']')) {
            if (element.getAttribute(attribute) === wanted) return element;
        }
        return null;
    };

    const findStop = (identity) => identity.kind === 'h'
        ? findInChunks(firstHeadings, 'data-h', identity.index)
        : findInChunks(firstTasks, 'data-t', identity.index);

    const focusElement = (element) => {
        element.focus({ preventScroll: true });
        element.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    };

    const moveFocus = (backwards, wide) => {
        const list = stopList(wide);
        if (list.length === 0) return;
        const current = document.activeElement;
        let target = null;
        if (current && list.includes(current)) {
            const i = list.indexOf(current);
            target = list[backwards ? Math.max(0, i - 1) : Math.min(list.length - 1, i + 1)];
        } else if (current && current !== document.body && (docElement.contains(current) || remoteBar.contains(current))) {
            // Focus on something outside this list: move to its neighbour in document order.
            const following = (element) => current.compareDocumentPosition(element) & Node.DOCUMENT_POSITION_FOLLOWING;
            target = backwards
                ? list.filter((element) => !following(element)).pop() || null
                : list.find(following) || null;
        } else if (backwards) {
            target = list.filter((element) => element.getBoundingClientRect().top < 0).pop() || null;
        } else {
            target = list.find((element) => element.getBoundingClientRect().top >= 0) || null;
        }
        if (target) focusElement(target);
    };

    document.addEventListener('keydown', (event) => {
        if (event.key === 'Tab' && !event.metaKey && !event.ctrlKey) {
            event.preventDefault();
            moveFocus(event.shiftKey, event.altKey);
            return;
        }
        if ((event.key === ' ' || event.key === 'Enter') && isTaskBox(event.target)) {
            event.preventDefault();
            // Each toggle writes to the file: a held key ticks once, not once per auto-repeat.
            if (event.repeat) return;
            if (!event.target.disabled && event.target.hasAttribute('data-t')) {
                postToggle(event.target);
            }
        }
    });

    // Space activates a checkbox on key up; it was already handled on key down.
    document.addEventListener('keyup', (event) => {
        if (event.key === ' ' && isTaskBox(event.target)) event.preventDefault();
    });

    // ---------- Clicks ----------

    /**
     * If `target` is in a link in the document, prevents the event's navigation and sends the link's
     * raw href. WebKit resolves an href against the shell's URL, losing what it said (`../x.md`),
     * and does not let the app cancel a same-document `#x` navigation; so the raw href is sent and
     * the navigation prevented here. The app refuses any navigation that still starts.
     */
    const sendLink = (event, target) => {
        const link = target.closest('a[href]');
        if (!link || !docElement.contains(link)) return;
        event.preventDefault();
        post({ type: 'link', href: link.getAttribute('href') });
    };

    docElement.addEventListener('click', (event) => {
        const target = event.target instanceof Element ? event.target : null;
        if (!target) return;
        if (isTaskBox(target)) {
            // The box changes only when the app calls setChecked.
            event.preventDefault();
            if (!target.disabled && target.hasAttribute('data-t')) postToggle(target);
            return;
        }
        const copy = target.closest('.copy');
        if (copy && docElement.contains(copy)) {
            const block = copy.parentElement;
            const code = block && (block.querySelector('pre code') || block.querySelector('pre'));
            post({ type: 'copy', text: code ? code.textContent : '' });
            return;
        }
        sendLink(event, target);
    });

    // A middle click (or another non-primary button) on a link takes the same path as a click. The
    // secondary button is left alone: it opens the context menu.
    docElement.addEventListener('auxclick', (event) => {
        if (event.button === 2) return;
        const target = event.target instanceof Element ? event.target : null;
        if (target) sendLink(event, target);
    });

    // A secondary click (or any other way of opening the context menu) reports the raw href of the
    // link under it, or null when it is not on a link in the document. The app aims the menu's Open
    // Link and Copy Link at that href; WebKit's own would use the one resolved against the shell.
    document.addEventListener('contextmenu', (event) => {
        const target = event.target instanceof Element ? event.target : null;
        const link = target ? target.closest('a[href]') : null;
        post({ type: 'contextLink', href: link && docElement.contains(link) ? link.getAttribute('href') : null });
    }, true);

    remoteButton.addEventListener('click', () => post({ type: 'loadRemoteImages' }));

    // ---------- The link status ----------

    /**
     * The link whose destination the app shows: the one under the pointer, or with the pointer on
     * none, the one with keyboard focus (Option-Tab). Each change is reported with the link's raw
     * href (or null for none), as a click is, so the app words it under its own link rules; WebKit's
     * resolved address would name the shell. `mouseover`, `mouseout`, `focusin` and `focusout` fire
     * only when the pointer crosses an element's edge or focus moves, so a still pointer, or one
     * moving within a link, costs nothing, and only a change is sent.
     */
    let pointerLink = null;
    let focusLink = null;
    let shownLink = null;

    const linkAt = (node) => {
        const link = node instanceof Element ? node.closest('a[href]') : null;
        return link && docElement.contains(link) ? link : null;
    };

    const reportLink = () => {
        const link = pointerLink || focusLink;
        if (link === shownLink) return;
        shownLink = link;
        post({ type: 'hover', href: link ? link.getAttribute('href') : null });
    };

    const pointAt = (link) => {
        pointerLink = link;
        reportLink();
    };

    /** Scrolling takes the pointer's status away until the pointer next enters a link; a focused
     *  link's stays (moving focus to a link scrolls it into view). */
    const forgetPointer = () => pointAt(null);

    /** New content: nothing is shown until a link is pointed at or focused again. */
    const forgetLinks = () => {
        focusLink = null;
        pointAt(null);
    };

    docElement.addEventListener('mouseover', (event) => pointAt(linkAt(event.target)));
    // Leaving for somewhere outside the document (the app's bar, the page's margin, outside the
    // view) brings no `mouseover` from the document, so leaving is reported here.
    docElement.addEventListener('mouseout', (event) => pointAt(linkAt(event.relatedTarget)));
    docElement.addEventListener('focusin', (event) => {
        focusLink = linkAt(event.target);
        reportLink();
    });
    docElement.addEventListener('focusout', (event) => {
        focusLink = linkAt(event.relatedTarget);
        reportLink();
    });

    // ---------- The app's functions ----------

    /** An array of `length` non-negative integers, each at least the one before. */
    const isIndexArray = (value, length) =>
        Array.isArray(value) && value.length === length
        && value.every((n, i) => Number.isSafeInteger(n) && n >= 0 && (i === 0 || n >= value[i - 1]));

    /**
     * Keeps the first `keep` chunks, removes the next `remove` and puts `insert` in their place,
     * keeping the element at the top of the view where it was and the focused stop focused. All in
     * one turn, so no frame shows an intermediate state.
     */
    const apply = (patch) => {
        const { keep, remove, insert } = patch;
        const count = chunks.length - remove + (Array.isArray(insert) ? insert.length : 0);
        if (!Number.isSafeInteger(keep) || !Number.isSafeInteger(remove) || keep < 0 || remove < 0
            || keep + remove > chunks.length || !Array.isArray(insert) || !insert.every((h) => typeof h === 'string')
            || !isIndexArray(patch.lines, count) || !isIndexArray(patch.firstTasks, count)
            || !isIndexArray(patch.firstHeadings, count)
            || !Number.isSafeInteger(patch.revision) || patch.revision < 0) {
            throw new TypeError('malformed patch');
        }

        // While a theme loads, the place meant to be shown is kept rather than the place at the top
        // of a layout that is about to change. (A heading scrolled to is placed again as itself.)
        adoptReadersScroll();
        const keepsIntended = intended !== null && intended.heading === undefined;
        const anchor = keepsIntended ? intended : anchorAtTop();
        const focused = stopIdentity(document.activeElement);

        for (const chunk of chunks.slice(keep, keep + remove)) chunk.remove();
        const fragment = document.createDocumentFragment();
        const added = insert.map((html) => {
            const chunk = document.createElement('section');
            chunk.className = 'chunk';
            chunk.innerHTML = html;
            fragment.append(chunk);
            return chunk;
        });
        docElement.insertBefore(fragment, chunks[keep + remove] || null);

        chunks = chunks.slice(0, keep).concat(added, chunks.slice(keep + remove));
        chunkIndex = new Map(chunks.map((chunk, i) => [chunk, i]));
        revision = patch.revision;
        lines = patch.lines.slice();
        firstTasks = patch.firstTasks.slice();
        firstHeadings = patch.firstHeadings.slice();
        headingElements = Array.from(docElement.querySelectorAll('[data-h]'));
        forgetLinks();

        notePlaced();
        if (anchor) {
            // An element in a kept chunk is the same element, whatever its line is now; one in a
            // removed chunk is replaced by what now stands at its line, since the chunks before the
            // change, and so the lines up to it, are the same as before.
            const element = anchor.element && anchor.element.isConnected ? anchor.element : elementForLine(anchor.line);
            if (element) {
                placeAt(element, anchor.offset);
                if (keepsIntended) intended = { element, line: lineOf(element), offset: anchor.offset };
            }
        }
        if (focused && !(document.activeElement && document.activeElement.isConnected
            && stopIdentity(document.activeElement))) {
            const stop = findStop(focused);
            if (stop && focusable(stop)) stop.focus({ preventScroll: true });
        }
        reportScroll();
    };

    const setChecked = (task, checked) => {
        if (!Number.isSafeInteger(task)) return;
        const box = findInChunks(firstTasks, 'data-t', task);
        if (box && isTaskBox(box)) box.checked = Boolean(checked);
    };

    const scrollTo = (position) => {
        if (!position || !Number.isSafeInteger(position.line) || !Number.isFinite(position.offset)) return;
        const element = elementForLine(position.line);
        if (element) placeAt(element, position.offset);
        rememberWhileThemeLoads({
            element, line: element ? lineOf(element) : position.line, offset: position.offset,
        });
        reportScroll();
    };

    /**
     * Goes to a heading (a sidebar pick, a heading command or a link to an anchor). Always a jump,
     * never a smooth scroll: the report sent straight after it must already name the heading, or
     * the app's current heading (which Next and Previous Heading start from) would be stale.
     */
    const scrollToHeading = (index) => {
        if (!Number.isSafeInteger(index)) return;
        const heading = findInChunks(firstHeadings, 'data-h', index);
        if (heading) {
            heading.scrollIntoView({ block: 'start', behavior: 'instant' });
            notePlaced();
            rememberWhileThemeLoads({ heading, index });
        }
        reportScroll();
    };

    /**
     * Go ▸ Top and Bottom: a jump to the start or the end of the document. The place at the top
     * afterwards is the one to keep while a theme loads, as for any of the app's scrolls.
     */
    const scrollToEdge = (bottom) => {
        const top = bottom ? document.documentElement.scrollHeight : 0;
        window.scrollTo({ left: 0, top, behavior: 'instant' });
        notePlaced();
        rememberWhileThemeLoads(anchorAtTop());
        reportScroll();
    };

    /**
     * Swaps the theme stylesheet. `revision` changes when a user theme's file is edited, so the
     * edited sheet has a new address and is fetched again. The place at the top now is kept until
     * the new sheet has loaded or failed, or for two seconds; a switch made while another is still
     * loading keeps the place already kept, and waits two seconds from now.
     */
    const setTheme = (id, revision) => {
        const href = 'theme.css?id=' + encodeURIComponent(String(id))
            + '&rev=' + encodeURIComponent(revision === undefined ? '' : String(revision));
        if (themeLink.getAttribute('href') === href) return;
        if (!themeLoading) {
            themeLoading = true;
            intended = anchorAtTop();
            notePlaced();
        }
        clearTimeout(themeTimer);
        themeTimer = setTimeout(themeSettled, api.themeWaitLimit);
        themeLink.setAttribute('href', href);
    };

    let noticeTimer = null;

    const api = {
        apply,
        setChecked,
        scrollTo,
        scrollToHeading,
        scrollToEdge,
        setTheme,
        /**
         * The app hid the link status for a reason of its own (the window stopped being key, a menu
         * opened): forget what was reported, without reporting, so the same link is reported again
         * when it is next pointed at or focused.
         */
        forgetLinkStatus() {
            pointerLink = null;
            focusLink = null;
            shownLink = null;
        },
        /** How long a notice shows, in milliseconds. */
        noticeDuration: 4000,
        /**
         * How long, in milliseconds, a theme switch holds the place while its stylesheet has neither
         * loaded nor failed. Read when a switch starts; a test may change it.
         */
        get themeWaitLimit() { return themeWaitLimit; },
        set themeWaitLimit(value) {
            if (Number.isFinite(value) && value >= 0) themeWaitLimit = value;
        },
        /** Shows `text` for `duration` milliseconds (the standard duration unless a test says otherwise). */
        notice(text, duration) {
            showBarText(noticeElement, String(text));
            noticeElement.hidden = false;
            clearTimeout(noticeTimer);
            noticeTimer = setTimeout(() => {
                noticeElement.hidden = true;
                showBarText(noticeElement, '');
            }, Number.isFinite(duration) ? duration : api.noticeDuration);
        },
        setRemoteImageNotice(count) {
            const n = Number.isSafeInteger(count) ? count : 0;
            remoteBar.hidden = n <= 0;
            showBarText(remoteText, n === 1
                ? 'This document has 1 remote image. Loading it tells its host you opened the document.'
                : 'This document has ' + n
                    + ' remote images. Loading them tells their hosts you opened the document.');
        },
    };
    Object.freeze(api);
    Object.defineProperty(window, 'mdp', { value: api, writable: false, configurable: false, enumerable: false });

    post({ type: 'ready' });
})();
