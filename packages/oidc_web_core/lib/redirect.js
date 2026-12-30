// The logic of the redirect page of `package:oidc` / `package:oidc_web_core`.
//
// An app's `redirect.html` loads this file from the package, so it isn't copied
// into the app, and a new version arrives with a package upgrade.
//
// The page works as a redirect_uri, post_logout_redirect_uri and
// frontchannel_logout_uri. As the last one it must be called like this:
//
//     redirect.html?requestType=front-channel-logout
//
// It speaks "wire v2" with the app on a BroadcastChannel:
//   1. it posts the incoming redirect,
//      {"v":2,"type":"redirect","uri":"<full redirect url>"} , and
//   2. it waits for the app to post back an acknowledgement,
//      {"v":2,"type":"ack","status":"ok"|"error","message":<string?>} ,
//      and only then shows a success / failure state.
//
// Rules for changing this file. A browser may keep an older copy of it, and the
// page around it is the app's own, so every version of this script has to work
// with every version of the app and of the page:
//   - channel names, storage keys, element ids, `data-` attributes and the
//     meaning of the fields of a message don't change;
//   - messages, and pages, only gain optional things; both sides ignore fields
//     and message types they don't know;
//   - a change that can't follow this needs a new `v`, and both sides keep
//     understanding the old one for a major version.
(function (start) {
    'use strict';

    // The texts and channel names are on the page, so a script tag in the head
    // without `defer` waits for it.
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', start);
    } else {
        start();
    }
})(function () {
    'use strict';

    // --- protocol / storage constants (keep in sync with the plugin) ---
    const WIRE_VERSION = 2;
    const stateNamespace = 'state';
    const stateResponseNamespace = 'response.state';
    const requestNamespace = 'request';

    // How long to wait for the app's ack before falling back to a neutral
    // "return to the app" state.
    const ACK_TIMEOUT_MS = 10000;

    // The texts of the page: an app sets them with `data-` attributes on the
    // element `oidc-card` (`data-logged-out` for `loggedOut`, and so on). The
    // text shown while working is the one the page starts with.
    const card = document.getElementById('oidc-card');
    const startTitle = document.getElementById('oidc-title');
    const pageTexts = (card && card.dataset) || {};
    // The channel names, for an app which changed them in its settings.
    const requestBroadcastChannel = pageTexts.requestChannel || 'oidc_flutter_web/request';
    const redirectBroadcastChannel = pageTexts.redirectChannel || 'oidc_flutter_web/redirect';
    const messages = {
        working: startTitle ? startTitle.textContent : '',
    };
    const defaults = {
        redirecting: 'Redirecting...',
        success: 'All done. You can now close this tab and return to the app.',
        loggedOut: 'You have been signed out. You can now close this tab and return to the app.',
        safeToClose: 'You can now close this tab and return to the app.',
        errorTitle: 'Something went wrong',
        appError: 'The request could not be completed. Please return to the app and try again.',
        noChannel: 'Your browser does not support cross-tab messaging. Please return to the app; it will continue automatically.',
    };
    for (const name of Object.keys(defaults)) {
        messages[name] = pageTexts[name] || defaults[name];
    }

    const channelSupported = typeof BroadcastChannel !== 'undefined';

    // Front-channel logout takes precedence; otherwise handle a redirect.
    if (!handleFrontChannelLogout()) {
        handleRedirect();
    }

    // --- redirect (redirect_uri / post_logout_redirect_uri) ---
    function handleRedirect() {
        render('status', messages.working, '');

        const errorInfo = parseError();
        let bc = null;
        let settled = false;
        let timer = null;

        function finish(state, title, detail, errorUri, close) {
            if (settled) {
                return;
            }
            settled = true;
            if (timer !== null) {
                clearTimeout(timer);
            }
            if (bc) {
                try { bc.close(); } catch (e) { /* ignore */ }
            }
            render(state, title, detail, errorUri);
            if (close) {
                attemptClose();
            }
        }

        // Before the app hears of the answer: it deletes the request when it is
        // done with it.
        let returnTo = null;
        try {
            returnTo = storeAnswer();
        } catch (e) {
            // The error may quote a stored value.
            console.error('the answer could not be stored');
        }

        // Open the channel BEFORE posting so an immediate ack isn't missed; a
        // BroadcastChannel never receives its own messages, so our own
        // "redirect" post won't come back to us.
        if (channelSupported) {
            try {
                bc = new BroadcastChannel(redirectBroadcastChannel);
                bc.onmessage = function (event) {
                    let msg;
                    try { msg = JSON.parse(event.data); } catch (e) { return; }
                    if (!msg || msg.v !== WIRE_VERSION || msg.type !== 'ack') {
                        return;
                    }
                    if (msg.status === 'ok') {
                        finish('status', messages.success, '', null, true);
                    } else {
                        finish('error', messages.errorTitle, msg.message || messages.appError, null, false);
                    }
                };
                bc.postMessage(JSON.stringify({
                    v: WIRE_VERSION,
                    type: 'redirect',
                    uri: window.location.toString(),
                }));
            } catch (e) {
                bc = null;
            }
        }

        // If this is a same-page launch, the SPA is navigated back to its
        // original url and reads the response from storage; the page unloads,
        // so there is no ack to await.
        if (returnTo) {
            window.location.assign(returnTo);
            render('status', messages.redirecting, '');
            return;
        }

        // The OP returned an error in the url (RFC 6749 sec 4.1.2.1): show it
        // immediately, we already know the outcome.
        if (errorInfo) {
            finish('error', messages.errorTitle, errorInfo.description || errorInfo.error, errorInfo.uri, true);
            return;
        }

        if (!bc) {
            // No channel: nothing to await, surface a neutral state.
            render('status', messages.working, messages.noChannel);
            attemptClose();
            return;
        }

        // Await the app's ack, with a timeout.
        timer = setTimeout(function () {
            finish('status', messages.safeToClose, '', null, true);
        }, ACK_TIMEOUT_MS);
    }

    // --- front-channel logout (frontchannel_logout_uri) ---
    function handleFrontChannelLogout() {
        const queryParams = new URLSearchParams(window.location.search);
        if (queryParams.get('requestType') !== 'front-channel-logout') {
            return false;
        }
        if (channelSupported) {
            try {
                // Plain-string wire: the front-channel listener consumes a
                // bare url.
                const bc = new BroadcastChannel(requestBroadcastChannel);
                bc.postMessage(window.location.toString());
                bc.close();
            } catch (e) { /* ignore */ }
        }
        // Marker for the flutter app: if this exists we don't auth the cached
        // user in `UserManager.init()`, and we clear cached data.
        setLocalStorage(requestNamespace, 'front-channel-logout', window.location.toString());
        render('status', messages.loggedOut, '');
        attemptClose();
        return true;
    }

    // Stores the response for the app. Returns the address to go to when this
    // tab has to return to the app: the original url when
    // webLaunchMode == samePage, and the start page when the app knows no such
    // request (any more). Otherwise returns null.
    function storeAnswer() {
        // A JARM response carries `state` only inside the signed `response`
        // JWT, and the app ignores plain parameters next to it, so when there
        // is one its unverified `state` is the storage key. It is used for
        // nothing else: the app verifies the JWT and requires its `state` to
        // equal this key.
        let state = jarmLookupState();
        if (!state && !hasJarmResponse()) {
            let dataSrc = new URLSearchParams(window.location.search);
            state = dataSrc.get('state');
            if (!state && window.location.hash) {
                dataSrc = new URLSearchParams(window.location.hash.substring(1));
                state = dataSrc.get('state');
            }
        }
        if (!state) {
            return null;
        }
        const stateDataRaw = getLocalStorage(stateNamespace, state);
        if (!stateDataRaw) {
            console.error('state not found');
            // The person went back and finished once more, for example.
            return isOpenedByApp() || !storesRequestsHere() ? null : startPage();
        }
        setLocalStorage(stateResponseNamespace, state, window.location.toString());
        const parsedStateString = parseStored(stateDataRaw);
        if (!parsedStateString) {
            console.error('parsed state is null');
            return null;
        }
        const webLaunchMode = parsedStateString.options?.webLaunchMode;
        if (webLaunchMode !== 'samePage') {
            return null;
        }
        const original_uri = parsedStateString.original_uri;
        if (!original_uri) {
            console.warn("it's preferred that original_uri is used when webLaunchMode is samePage.");
            return null;
        }
        return sameSiteAddress(original_uri);
    }

    // Whether a running app has opened this window, and closes it: a popup, a
    // new tab or a hidden frame.
    function isOpenedByApp() {
        if (window.parent !== window) {
            return true;
        }
        try {
            return !!window.opener && window.opener.location.origin === window.location.origin;
        } catch (e) {
            return false; // opened by another site
        }
    }

    // Whether the app has ever stored a request where this page looks.
    // Otherwise none can be found here, and an app may still be waiting.
    function storesRequestsHere() {
        return localStorage.getItem('oidc.keys.' + stateNamespace) !== null;
    }

    // The app's start page: the folder the page is in.
    function startPage() {
        return new URL('./', window.location.href).href;
    }

    // The page returns only to addresses of the same site: http(s) on its own
    // origin. Anything else goes to the app's start page. The message names no
    // address.
    function sameSiteAddress(address) {
        try {
            const url = new URL(address, window.location.href);
            if ((url.protocol === 'http:' || url.protocol === 'https:') &&
                url.origin === window.location.origin) {
                return url.href;
            }
        } catch (e) { /* not an address */ }
        console.warn('original_uri is not an address of this site; going to the start page.');
        return startPage();
    }

    // Whether the query or the fragment carries a JARM `response`.
    function hasJarmResponse() {
        if (new URLSearchParams(window.location.search).has('response')) {
            return true;
        }
        return !!window.location.hash &&
            new URLSearchParams(window.location.hash.substring(1)).has('response');
    }

    // Returns the `state` claim of a JARM `response` JWT (query first, then
    // fragment) without verifying it, or null. Used only to find the flow's
    // stored state; never trusted.
    function jarmLookupState() {
        const sources = [window.location.search];
        if (window.location.hash) {
            sources.push(window.location.hash.substring(1));
        }
        for (const source of sources) {
            const jwt = new URLSearchParams(source).get('response');
            if (!jwt) {
                continue;
            }
            const parts = jwt.split('.');
            if (parts.length !== 3) {
                return null;
            }
            try {
                let b64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
                while (b64.length % 4) {
                    b64 += '=';
                }
                const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
                const claims = JSON.parse(new TextDecoder().decode(bytes));
                return typeof claims.state === 'string' ? claims.state : null;
            } catch (e) {
                return null;
            }
        }
        return null;
    }

    // Parses error/error_description/error_uri from both the query and the
    // fragment (RFC 6749 sec 4.1.2.1). Returns null when there is none.
    function parseError() {
        function read(params) {
            const error = params.get('error');
            if (!error) {
                return null;
            }
            return {
                error: error,
                description: params.get('error_description'),
                uri: params.get('error_uri'),
            };
        }
        const fromQuery = read(new URLSearchParams(window.location.search));
        if (fromQuery) {
            return fromQuery;
        }
        if (window.location.hash) {
            return read(new URLSearchParams(window.location.hash.substring(1)));
        }
        return null;
    }

    // Best-effort close. Only works for tabs the script itself opened (newPage /
    // popup); for email-link orphan tabs it's a silent no-op, so the visible
    // copy always tells the user they may close manually.
    function attemptClose() {
        try { window.close(); } catch (e) { /* ignore */ }
    }

    // Renders a state. `title`/`detail` are set with textContent so the
    // attacker-influenced error params can never inject markup.
    function render(state, title, detail, errorUri) {
        const titleEl = document.getElementById('oidc-title');
        const detailEl = document.getElementById('oidc-detail');
        const errUriEl = document.getElementById('oidc-error-uri');
        if (card) {
            card.setAttribute('data-state', state);
        }
        if (titleEl) {
            titleEl.textContent = title || '';
        }
        if (detailEl) {
            detailEl.textContent = detail || '';
        }
        if (!errUriEl) {
            return;
        }
        // Only render http(s) error_uri values, and as text/link only.
        if (errorUri && /^https?:\/\//i.test(errorUri)) {
            errUriEl.textContent = '';
            const a = document.createElement('a');
            a.href = errorUri;
            a.textContent = errorUri;
            a.rel = 'noopener noreferrer';
            errUriEl.appendChild(a);
            errUriEl.hidden = false;
        } else if (errorUri) {
            errUriEl.textContent = errorUri;
            errUriEl.hidden = false;
        } else {
            errUriEl.textContent = '';
            errUriEl.hidden = true;
        }
    }

    // The browser's own parse error quotes the input, and stored values hold
    // the state and the nonce.
    function parseStored(raw) {
        try {
            return JSON.parse(raw);
        } catch (e) {
            throw new SyntaxError('a stored value is not valid JSON');
        }
    }

    function getLocalStorage(namespace, key) {
        const rawRes = localStorage.getItem('oidc.' + namespace + '.' + key);
        if (!rawRes) {
            return null;
        }
        return rawRes;
    }

    function setLocalStorage(namespace, key, value) {
        const keysEntryKey = 'oidc.keys.' + namespace;
        var keys = localStorage.getItem(keysEntryKey);
        if (!keys) {
            keys = "[]";
        }
        const parsedKeys = parseStored(keys);
        if (!(parsedKeys instanceof Array)) {
            console.error('parsedKeys is not an array.');
        }
        parsedKeys.push(key);
        localStorage.setItem(keysEntryKey, JSON.stringify(parsedKeys));
        localStorage.setItem('oidc.' + namespace + '.' + key, value);
    }
});
