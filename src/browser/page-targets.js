// What a page offers to act on, read inside the page (bead v3-0tw.2). Injected
// by the browser tool; it reports each element a person would act on with its
// accessible role and name, its input type, a ranked list of selectors to find
// it again, and whether it is a sensitive field. It never reads what a field
// holds into a name, a selector or anything returned.
//
// Adapted from OpenBot (https://github.com/CopilotKit/openbot), MIT License,
// Copyright (c) 2026 CopilotKit: extension/src/content/targeting.ts (roles,
// names, selectors and their scores, after Playwright's selector generator),
// shared/recorder-masking.ts (isSensitiveTarget, holdsValue, the one-time code
// field rules) and extension/src/content/masking-context.ts (rows of code
// boxes; once sensitive, always sensitive). What is pAI's own: the walk over
// the page (visible elements, open shadow roots), the snapshot's shape, and
// resolve().
(() => {
  if (window.__paiTargets) return;

  // ---- targeting.ts --------------------------------------------------------
  const TEST_ATTRIBUTES = ["data-testid", "data-test-id", "data-test", "data-qa", "data-cy", "data-qa-id",
    "data-testing", "data-e2e", "data-automation-id", "data-test-selector"];
  const MAX_NAME = 200, MAX_TEXT_NAME = 60, MAX_TEXT_SELECTOR = 80, MAX_CSS_DEPTH = 5;
  const NAMED_BY_CONTENT = new Set(["button", "cell", "checkbox", "columnheader", "gridcell", "heading", "link",
    "menuitem", "menuitemcheckbox", "menuitemradio", "option", "radio", "row", "rowheader", "switch", "tab",
    "tooltip", "treeitem", "listitem"]);
  const CLICKED_BY_TEXT = new Set(["button", "link", "menuitem", "menuitemcheckbox", "menuitemradio", "tab",
    "option", "checkbox", "radio", "switch", "treeitem"]);

  const squash = (text, max = MAX_NAME) => (text ?? "").replace(/\s+/g, " ").trim().slice(0, max).trimEnd();

  function isGuidLike(id) {
    let last, transitions = 0;
    for (const c of id) {
      if (c === "-" || c === "_") continue;
      const type = c >= "a" && c <= "z" ? "lower" : c >= "A" && c <= "Z" ? "upper" : c >= "0" && c <= "9" ? "digit" : "other";
      if (type === "lower" && last === "upper") { last = type; continue; }
      if (last && last !== type) transitions++;
      last = type;
    }
    return transitions >= id.length / 4;
  }
  const isGeneratedId = (id) =>
    id.length > 64 || /[:]/.test(id) || /\d{4,}/.test(id) || /(?=[0-9a-f]*\d)[0-9a-f]{8,}/i.test(id) ||
    /^(?:ember|ext-gen|yui_|gwt-|mui-|radix-|headlessui-|react-aria|rc-|downshift-|uid-|id-)/i.test(id) || isGuidLike(id);

  const IMPLICIT_ROLES = { a: "link", button: "button", textarea: "textbox", summary: "button", option: "option",
    img: "img", h1: "heading", h2: "heading", h3: "heading", h4: "heading", h5: "heading", h6: "heading",
    li: "listitem", nav: "navigation", form: "form", table: "table", dialog: "dialog" };
  const EDITABLE = '[contenteditable]:not([contenteditable="false"])';

  function roleOf(element) {
    const explicit = element.getAttribute("role")?.trim().split(/\s+/)[0];
    if (explicit) return explicit;
    const tag = element.localName;
    if (tag === "a") return element.hasAttribute("href") ? "link" : null;
    if (tag === "input") {
      const type = (element.getAttribute("type") ?? "text").toLowerCase();
      if (["button", "submit", "reset", "image"].includes(type)) return "button";
      if (type === "checkbox" || type === "radio") return type;
      if (type === "range") return "slider";
      if (type === "number") return "spinbutton";
      if (type === "search") return "searchbox";
      if (type === "hidden") return null;
      return "textbox";
    }
    if (tag === "select") return element.multiple || element.size > 1 ? "listbox" : "combobox";
    if (element.matches(EDITABLE)) return "textbox";
    return IMPLICIT_ROLES[tag] ?? null;
  }
  function inputTypeOf(element) {
    if (element instanceof HTMLInputElement) return (element.getAttribute("type") ?? "text").toLowerCase();
    if (element instanceof HTMLTextAreaElement) return "textarea";
    if (element instanceof HTMLSelectElement) return element.multiple ? "select-multiple" : "select-one";
    if (element.matches(EDITABLE)) return "contenteditable";
    return undefined;
  }
  const isField = (element) => element instanceof HTMLInputElement || element instanceof HTMLTextAreaElement ||
    element instanceof HTMLSelectElement || element.matches(EDITABLE);
  const SILENT = new Set(["script", "style", "noscript", "template"]);

  function visibleText(element, max = MAX_NAME) {
    if (isField(element)) return "";
    const parts = [];
    let length = 0;
    const walker = element.ownerDocument.createTreeWalker(element, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node && length <= max; node = walker.nextNode()) {
      const parent = node.parentElement;
      if (parent && (SILENT.has(parent.localName) || parent.closest('[hidden], [aria-hidden="true"]'))) continue;
      const text = node.nodeValue?.trim();
      if (!text) continue;
      parts.push(text);
      length += text.length + 1;
    }
    return squash(parts.join(" "), max);
  }
  function labelText(element) {
    const labels = element.labels;
    if (labels && labels.length > 0) return squash([...labels].map((label) => label.textContent).join(" "));
    const wrapping = element.closest("label");
    return wrapping ? squash(wrapping.textContent) : "";
  }
  function isActionable(element) {
    if (isField(element)) return !(element instanceof HTMLInputElement && element.type === "hidden");
    if (element.localName === "button" || element.localName === "summary") return true;
    if (element.localName === "a" && element.hasAttribute("href")) return true;
    const role = roleOf(element);
    return role !== null && CLICKED_BY_TEXT.has(role);
  }
  function nameOf(element) {
    const labelledBy = element.getAttribute("aria-labelledby");
    if (labelledBy) {
      const text = squash(labelledBy.split(/\s+/).map((id) => element.ownerDocument.getElementById(id)?.textContent ?? "").join(" "));
      if (text) return text;
    }
    const aria = squash(element.getAttribute("aria-label"));
    if (aria) return aria;
    if (isField(element)) {
      const label = labelText(element);
      if (label) return label;
    } else {
      const role = roleOf(element);
      const text = role === null || NAMED_BY_CONTENT.has(role) ? visibleText(element, MAX_TEXT_NAME) : "";
      if (text) return text;
    }
    for (const attribute of ["placeholder", "title", "alt"]) {
      const text = squash(element.getAttribute(attribute));
      if (text) return text;
    }
    if (element instanceof HTMLInputElement && ["button", "submit", "reset"].includes(element.type)) return squash(element.value);
    return "";
  }

  const quote = (text) => `"${text.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
  const cssIdent = (text) => (typeof CSS !== "undefined" && CSS.escape ? CSS.escape(text) : text.replace(/[^a-zA-Z0-9_-]/g, (c) => `\\${c}`));
  const rootOf = (element) => {
    const root = element.getRootNode();
    return root.nodeType === Node.DOCUMENT_NODE || root.nodeType === Node.DOCUMENT_FRAGMENT_NODE ? root : null;
  };
  function findsOnly(element, selector) {
    try {
      const found = rootOf(element)?.querySelectorAll(selector);
      return found?.length === 1 && found[0] === element;
    } catch { return false; }
  }
  function anchorOf(element) {
    for (const attribute of TEST_ATTRIBUTES) {
      const value = element.getAttribute(attribute);
      const selector = value ? `[${attribute}=${quote(value)}]` : null;
      if (selector && findsOnly(element, selector)) return selector;
    }
    const id = element.getAttribute("id");
    if (id && !isGeneratedId(id)) return `#${cssIdent(id)}`;
    return null;
  }
  function cssPath(element) {
    const parts = [];
    let current = element;
    while (current && parts.length < MAX_CSS_DEPTH) {
      if (parts.length > 0) {
        const anchor = anchorOf(current);
        if (anchor) { parts.unshift(anchor); return parts.join(" > "); }
      }
      const tag = current.localName, parent = current.parentElement;
      if (!parent) { parts.unshift(tag); break; }
      const same = [...parent.children].filter((child) => child.localName === tag);
      parts.unshift(same.length > 1 ? `${tag}:nth-of-type(${same.indexOf(current) + 1})` : tag);
      current = parent;
    }
    return parts.join(" > ");
  }
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const volatilePart = (part) => part.length > 64 || UUID.test(part) || /^[0-9a-f]{16,}$/i.test(part) ||
    /^\d{10,}$/.test(part) || (part.length >= 8 && isGuidLike(part));
  const VOLATILE_PARAMS = /^(?:_|t|ts|cb|sid|code|state|nonce|sig|signature|expires?|timestamp|session(?:_?id)?|(?:access_|auth_|id_|refresh_)?token|auth|key|api_?key|jsessionid|phpsessid)$/i;
  const decoded = (part) => { try { return decodeURIComponent(part); } catch { return part; } };
  function stableHref(element) {
    const raw = element.getAttribute("href")?.trim();
    if (!raw || raw === "#" || raw.length > 200) return null;
    let url;
    try { url = new URL(raw, element.ownerDocument.baseURI); } catch { return null; }
    if (url.protocol !== "http:" && url.protocol !== "https:") return null;
    if (url.username || url.password) return null;
    if (url.pathname.split("/").filter(Boolean).some((segment) => volatilePart(decoded(segment)))) return null;
    for (const [key, value] of url.searchParams) if (VOLATILE_PARAMS.test(key) || volatilePart(value)) return null;
    return raw;
  }
  const SCORE = { testid: 1, otherTestid: 2, role: 100, text: 180, id: 500, name: 520, href: 530, css: 10_000_000 };
  const NOT_UNIQUE = 10_000, MAX_ROLE_SCAN = 500;
  const IMPLICIT_ROLE_QUERY = { link: "a[href], area[href]", button: "button, input, summary",
    textbox: "input, textarea, [contenteditable]", searchbox: "input", spinbutton: "input", slider: "input",
    checkbox: "input", radio: "input", combobox: "select, input", listbox: "select", option: "option", img: "img",
    heading: "h1, h2, h3, h4, h5, h6", listitem: "li", navigation: "nav", form: "form", table: "table", dialog: "dialog" };
  function sameRole(root, role) {
    const implicit = IMPLICIT_ROLE_QUERY[role];
    try { return [...root.querySelectorAll(implicit ? `${implicit}, [role]` : "[role]")].filter((o) => roleOf(o) === role); }
    catch { return []; }
  }
  function uniqueByRole(element, role, name, text) {
    const root = rootOf(element);
    if (!root) return { role: false, text: false };
    const candidates = sameRole(root, role);
    if (candidates.length > MAX_ROLE_SCAN) return { role: false, text: false };
    let named = 0, written = 0;
    for (const other of candidates) {
      if (other === element) continue;
      if (name && nameOf(other) === name) named++;
      if (text && visibleText(other, MAX_TEXT_SELECTOR + 1) === text) written++;
      if (named > 0 && written > 0) break;
    }
    return { role: named === 0, text: written === 0 };
  }
  // echoes: a sensitive field's handles never carry its value (OpenBot passes the
  // values it has hashed; we never read values, so nothing echoes).
  function selectorsOf(element, role, name) {
    const candidates = [];
    const add = (by, selector, score, unique) => candidates.push({ by, selector, score: unique ? score : score + NOT_UNIQUE });
    const tag = element.localName;
    for (const attribute of TEST_ATTRIBUTES) {
      const value = element.getAttribute(attribute);
      if (!value) continue;
      const selector = `[${attribute}=${quote(value)}]`;
      add("testid", selector, attribute === "data-testid" ? SCORE.testid : SCORE.otherTestid, findsOnly(element, selector));
    }
    const text = role && CLICKED_BY_TEXT.has(role) ? visibleText(element, MAX_TEXT_SELECTOR + 1) : "";
    const byRole = role && name;
    const byText = text && text.length <= MAX_TEXT_SELECTOR;
    const unique = role && (byRole || byText) ? uniqueByRole(element, role, byRole ? name : "", byText ? text : "") : { role: false, text: false };
    if (byRole) add("role", `role=${role}[name=${quote(name)}]`, SCORE.role, unique.role);
    if (byText) add("text", `text=${quote(text)}`, SCORE.text, unique.text);
    const id = element.getAttribute("id");
    if (id && !isGeneratedId(id)) { const s = `#${cssIdent(id)}`; add("id", s, SCORE.id, findsOnly(element, s)); }
    const nameAttribute = element.getAttribute("name");
    if (nameAttribute) { const s = `${tag}[name=${quote(nameAttribute)}]`; add("name", s, SCORE.name, findsOnly(element, s)); }
    const href = stableHref(element);
    if (href) { const s = `${tag}[href=${quote(href)}]`; add("href", s, SCORE.href, findsOnly(element, s)); }
    candidates.push({ by: "css", selector: cssPath(element), score: SCORE.css });
    return candidates.sort((a, b) => a.score - b.score).map(({ by, selector, score }) => ({ by, selector, unique: score < NOT_UNIQUE || by === "css" }));
  }

  // ---- recorder-masking.ts and masking-context.ts --------------------------
  const SENSITIVE_FIELD = /password|secret|token|one.time|verification|credit.card|security.code|passcode|card.?(?:number|num|no)(?![a-z])|cardholder|card.?verification|(?:^|[^a-z])(?:cc-|(?:cvc|cvv|csc|pin|otp)(?![a-z]))/i;
  const AUTH_URL_WORDS = / (?:auth(?!or)[a-z\d]*|oauth[a-z\d]*|login|logon|log in|signin|sign in|sso|saml|oidc|openid|mfa|2 ?fa|two ?factor|2 ?step|two ?step|otp|totp|verif[a-z]*|tokens?|callback|challenge) /;
  const ONE_TIME_CODE_FIELD = / (?:otp|otc|totp|hotp|one ?time|2 ?fa|2 ?step|two ?step|2 ?factor|two ?factor|multi ?factor|mfa|2sv|pass ?codes?|verif[a-z]*|security ?codes?|auth ?codes?|authentication ?codes?|authenticator|authorization ?codes?|access ?codes?|sms ?codes?|log ?in ?codes?|sign ?in ?codes?|confirmation ?codes?|recovery ?codes?|backup ?codes?) /;
  const ORDINARY_CODE = / (?:zip|postal|post|promo|promotion|promotional|coupon|discount|voucher|gift|referral|invite|invitation|country|area|dial|dialing|dialling|calling|region|language|lang|locale|currency|product|item|sku|article|order|tracking|reference|source|embed|html|qr|bar|error|status|response|reason|tax|vat|tariff|hs|sic|naics|icd|cpt|cost|gl|project|course|class|department|dept|store|branch|airport|iata|station|color|colour|hex|swift|bic|sort|bank) codes?(?= )/g;
  const CODE_WORD = / codes? /;
  const DIGIT_COUNT = / (?:\d+|four|five|six|seven|eight) ?(?:digit|character|char)s? /;
  const ORDINARY_NUMBER = / (?:zip|zipcode|postal|postcode|post code|year|years|yyyy|yy|month|mm|day|dd|date|dob|birth[a-z]*|bday[a-z]*|age|qty|quantity|amount|price|cost|total|count|tip|percent[a-z]*|weight|height|width|length|size|page|sku|product|item|order|tracking|house|street|address[a-z]*|apt|suite|building|floor|unit|extension|ext|country|area|dial[a-z]*|promo[a-z]*|coupon|discount|voucher|gift|referral|invite|currency|number of) /;
  const DELIVERED_TO_PERSON = / (?:(?:we|we ve|we have|we just|we ll|we will|just|was|were|been|has been|have been|that|which|being) (?:just )?(?:sent|texted|txted|emailed|e mailed|messaged|mailed|smsed)|(?:sent|texted|txted|emailed|e mailed|messaged|mailed|delivered) (?:(?:it|this|them|you|a|an|the|code|codes|pin|number|digits|just) )*(?:to (?:you|your|\d)|you |your )|(?:by|via|in (?:the|your|a|an)|from (?:the|your|a|an)|over) (?:text|txt|sms|email|e mail)(?: message)? )/;
  const ORDINARY_DELIVERED = / (?:invoice|receipt|reference|ref|ticket|case|booking|reservation|itinerary|tracking|order|shipment|parcel|package|link|address|url|how many|how much|items|units|times) /;
  const DIGITS_PATTERN = /^\^?(?:\\d|\[(?:0-9|\\d) ?\])(?:[*+]|\{(\d+)(?:,(\d*))?\})\$?$/;
  const TEXT_INPUT_TYPES = new Set(["", "text", "tel", "number", "password", "search"]);
  const FIELD_HINT_ATTRIBUTE = /^(?:class|data-(?:test-?id|test|testing-?id|qa|cy|e2e|automation-?id|tid|hook))$/i;
  const NAMING_INPUT_TYPES = new Set(["submit", "button", "reset", "image", "checkbox", "radio", "range", "color"]);
  const TEXT_ENTRY_ROLE = /^(?:textbox|searchbox|combobox)$/i;

  const fieldWords = (text) => ` ${text.replace(/([a-z])(?=[A-Z])/g, "$1 ").replace(/(\d)(?=[A-Z][a-z])/g, "$1 ")
    .replace(/([A-Z]+)(?=[A-Z][a-z])/g, "$1 ").toLowerCase().split(/[^a-z\d]+/).filter(Boolean).join(" ")} `;
  function authFlowUrl(url) {
    if (!url) return false;
    let where;
    try { const p = new URL(url); where = `${p.hostname} ${p.pathname}`; } catch { where = url.replace(/[?#].*$/, ""); }
    return AUTH_URL_WORDS.test(fieldWords(decoded(where)));
  }
  function numericFieldLength(attributes) {
    const pattern = DIGITS_PATTERN.exec((attributes.pattern ?? "").trim());
    const numeric = attributes.inputmode?.toLowerCase() === "numeric" || attributes.type?.toLowerCase() === "tel" || pattern !== null;
    if (!numeric) return NaN;
    const declared = Number.parseInt(attributes.maxlength ?? "", 10);
    return Number.isFinite(declared) ? declared : Number.parseInt(pattern?.[2] || pattern?.[1] || "", 10);
  }
  const hasCodeShape = (attributes) => { const n = numericFieldLength(attributes); return n >= 4 && n <= 8; };
  // OpenBot's isOneTimeCodeField, without the value test: we never read the value.
  function isOneTimeCodeField(tag, attributes, label, url) {
    const editable = tag === "textarea" || (attributes.contenteditable !== undefined && attributes.contenteditable !== "false");
    const input = tag === "input" && TEXT_INPUT_TYPES.has((attributes.type ?? "").toLowerCase());
    if (!input && !editable) return false;
    const words = fieldWords([label, attributes["aria-label"], attributes.placeholder, attributes.title, attributes.name,
      attributes.id, attributes.autocomplete,
      ...Object.entries(attributes).filter(([n]) => FIELD_HINT_ATTRIBUTE.test(n)).map(([, v]) => v)]
      .filter((p) => typeof p === "string").join(" ").slice(0, 2000));
    if (ONE_TIME_CODE_FIELD.test(words)) return true;
    if (DELIVERED_TO_PERSON.test(words) && !ORDINARY_DELIVERED.test(words) && !ORDINARY_NUMBER.test(words) &&
        words.replace(ORDINARY_CODE, "") === words) {
      const length = Number.parseInt(attributes.maxlength ?? "", 10);
      if (attributes.inputmode?.toLowerCase() === "numeric" || DIGITS_PATTERN.test((attributes.pattern ?? "").trim()) ||
          (length >= 4 && length <= 8) || authFlowUrl(url)) return true;
    }
    if (!input) return false;
    const shape = hasCodeShape(attributes);
    if (CODE_WORD.test(words.replace(ORDINARY_CODE, "")) && (DIGIT_COUNT.test(words) || shape || authFlowUrl(url))) return true;
    return (shape || numericFieldLength(attributes) === 1) && !ORDINARY_NUMBER.test(words);
  }
  function holdsValue(tag, attributes) {
    if (tag === "input") return !NAMING_INPUT_TYPES.has((attributes.type ?? "").trim().toLowerCase());
    if (tag === "textarea" || tag === "select") return true;
    const editable = attributes.contenteditable;
    if (typeof editable === "string" && editable.toLowerCase() !== "false") return true;
    return TEXT_ENTRY_ROLE.test((attributes.role ?? "").trim().split(/\s+/)[0] ?? "");
  }
  // A row of 4 to 8 one-character boxes, as a one-time code is typed (masking-context.ts codeBoxes).
  const BOX_TYPES = new Set(["", "text", "tel", "number", "password"]);
  const isBoxType = (e) => e instanceof HTMLInputElement && BOX_TYPES.has((e.getAttribute("type") ?? "").toLowerCase());
  const isOneCharBox = (e) => isBoxType(e) && e.maxLength === 1;
  const isNumericBox = (e) => isBoxType(e) && e.maxLength <= 1 &&
    (e.getAttribute("inputmode")?.toLowerCase() === "numeric" || e.getAttribute("type")?.toLowerCase() === "tel" ||
     /^\^?(?:\\d|\[0-9)/.test(e.getAttribute("pattern") ?? ""));
  const inRow = (field, boxes) => (boxes.length >= 4 && boxes.length <= 8 && boxes.includes(field) ? boxes : null);
  function codeBoxes(field) {
    if (!isBoxType(field)) return null;
    if (field.maxLength === 1) {
      let container = field.parentNode;
      for (let depth = 0; container && depth <= 3; depth++) {
        const boxes = [...container.querySelectorAll("input")].filter(isOneCharBox);
        if (boxes.length >= 4) return inRow(field, boxes);
        if (container instanceof HTMLFormElement || !(container instanceof Element)) break;
        container = container.parentNode;
      }
      return field.form ? inRow(field, [...field.form.elements].filter(isOneCharBox)) : null;
    }
    const parent = field.parentNode;
    return parent && isNumericBox(field) ? inRow(field, [...parent.children].filter(isNumericBox)) : null;
  }
  function maskingLabel(field) {
    const parts = [];
    for (const label of [...(field.labels ?? [])]) parts.push(label.textContent ?? "");
    const root = field.getRootNode();
    for (const id of (field.getAttribute("aria-labelledby") ?? "").split(/\s+/).filter(Boolean)) {
      const named = root.getElementById?.(id) ?? document.getElementById(id);
      if (named) parts.push(named.textContent ?? "");
    }
    return parts.join(" ").slice(0, 1000);
  }
  // pAI's addition (Alpha, Beta, 2026-11-20): the ordinary words of account
  // recovery, which OpenBot's rule has none of. A security question's answer
  // is a credential with no password type and no code shape. "answer" will
  // sometimes overreach, which is the right direction to be wrong in.
  const RECOVERY_FIELD = /(?:^|[^a-z])(?:security.?question|secret.?question|maiden|first.?pet|seed.?phrase|mnemonic|pass.?phrase|site.?word|private.?key)(?![a-z])/i;
  // Ordinary words that name a secret only where one is being asked for
  // (Alpha: "Your answer" on a quiz is not a credential): counted on a sign-in
  // or verification page, or inside a recovery form, and nowhere else.
  const RECOVERY_WORD_IN_CONTEXT = /(?:^|[^a-z])(?:answer|recovery|memorable)(?![a-z])/i;
  // A form whose own words are an account-recovery or identity-check flow
  // collects a secret in every text field, judged once for the form.
  const RECOVERY_FORM = /security question|secret question|recover (?:your|my)? ?account|account recovery|verify (?:your|my)? ?identity|identity verification|answer (?:your|the) (?:security )?questions?/i;
  const recoveryForms = new WeakMap();
  function inRecoveryForm(element) {
    const form = element.closest("form, [role=form], fieldset");
    if (!form) return false;
    if (!recoveryForms.has(form)) recoveryForms.set(form, RECOVERY_FORM.test((form.textContent ?? "").slice(0, 4000)));
    return recoveryForms.get(form);
  }
  // pAI's addition (the gym's unlabelled card field, Alpha and Beta): a numeric
  // text field sized for a card number, 13 to 19 digits by maxlength or size,
  // is one, whatever it is called. Postcodes and phone numbers are shorter.
  function cardShape(tag, attributes) {
    if (tag !== "input" || !TEXT_INPUT_TYPES.has((attributes.type ?? "").toLowerCase())) return false;
    const numeric = attributes.inputmode?.toLowerCase() === "numeric" || /^\^?(?:\\d|\[0-9)/.test(attributes.pattern ?? "") ||
      /cc-number|card/i.test(attributes.autocomplete ?? "");
    const length = Number.parseInt(attributes.maxlength ?? attributes.size ?? "", 10);
    return numeric && length >= 13 && length <= 23;
  }
  const everSensitive = new WeakSet();            // a show-password toggle flips the type: once sensitive, always
  function isSensitive(element) {
    if (everSensitive.has(element)) return true;
    const tag = element.localName;
    const attributes = Object.fromEntries([...element.attributes].map(({ name, value }) => [name, value]));
    if (!holdsValue(tag, attributes)) return false;
    const label = maskingLabel(element);
    const words = [label, attributes["aria-label"], attributes.placeholder, attributes.title, attributes.name,
      attributes.id, attributes.autocomplete].filter((p) => typeof p === "string").join(" ");
    const sensitive = attributes.type === "password" || SENSITIVE_FIELD.test(words) || RECOVERY_FIELD.test(words) ||
      (RECOVERY_WORD_IN_CONTEXT.test(words) && (secretPage(location.href) || inRecoveryForm(element))) ||
      (TEXT_INPUT_TYPES.has((attributes.type ?? "").toLowerCase()) || tag === "textarea") && inRecoveryForm(element) ||
      isOneTimeCodeField(tag, attributes, label, location.href) || codeBoxes(element) !== null ||
      cardShape(tag, attributes);
    if (sensitive) everSensitive.add(element);
    return sensitive;
  }
  // demonstration-rules.ts: a name never shows an address or a long token.
  const scrubName = (name) => name.replace(/[A-Za-z0-9_+/=-]{32,}/g, "[redacted]").replace(/[^\s@]+@[^\s@]+/g, "[redacted]");
  const clean = (text) => scrubName(text) === text;
  // The page's own address, with what a callback or a session carries taken out
  // (Beta, Alpha, 2026-11-20: ?code=&state= on an OAuth callback is exactly
  // where a secret sits): the same rules stableHref applies to a link.
  // Two questions, kept apart (Alpha): a page that ASKS for a secret, and a
  // path word that HANDS one out in the segment after it. The address scrub
  // needs both; whether a field is sensitive needs only the first.
  const ASKING_WORDS = "reset|reset-password|password-reset|forgot|forgot-password|recover|recovery|unlock|verify|verification|confirm|activate|auth|login|signin|sign-in|mfa|2fa|otp";
  const HANDING_WORDS = "confirmation|activation|invite|invitation|magic|magic-link|token|t|unsubscribe|share|s";
  const SECRET_ASKING_PATH = new RegExp(`^(?:${ASKING_WORDS})$`, "i");
  const SECRET_PATH_WORD = new RegExp(`^(?:${ASKING_WORDS}|${HANDING_WORDS})$`, "i");
  // A page where a secret is asked for: a sign-in or verification address, or a
  // path word that asks for one (/forgot-password, /recover, /reset). Shares its
  // words with the address scrub, so /reset/ means the same in both halves.
  function secretPage(href) {
    if (authFlowUrl(href)) return true;
    try { return new URL(href).pathname.split("/").some((seg) => SECRET_ASKING_PATH.test(decoded(seg))); }
    catch { return false; }
  }
  function scrubUrl(href) {
    let url;
    try { url = new URL(href); } catch { return "[unreadable address]"; }
    url.username = ""; url.password = ""; url.hash = "";
    // A path segment is a secret when it is volatile, carries a long token or
    // an address, mixes letters and digits at twelve characters or more, or
    // follows a word that hands one out: /reset/<token> is the shape a reset
    // link takes (Alpha, Delta).
    const segs = url.pathname.split("/");
    url.pathname = segs.map((seg, i) => {
      const d = decoded(seg);
      const after = i > 0 && SECRET_PATH_WORD.test(decoded(segs[i - 1]));
      return seg && (volatilePart(d) || !clean(d) || (d.length >= 12 && /[a-z]/i.test(d) && /\d/.test(d)) ||
                     (after && d.length >= 6)) ? "REDACTED" : seg;
    }).join("/");
    for (const [key, value] of [...url.searchParams])
      if (VOLATILE_PARAMS.test(key) || volatilePart(value) || !clean(value)) url.searchParams.set(key, "REDACTED");
    return url.toString().replace(/REDACTED/g, "[redacted]");
  }
  // A field's type can change after it was first judged (a show-password
  // toggle): watched from the moment the script is in the page, not only when
  // a snapshot happens to look (Beta).
  new MutationObserver((changes) => {
    for (const c of changes) if (c.target instanceof Element && c.oldValue === "password") everSensitive.add(c.target);
  }).observe(document, { subtree: true, attributes: true, attributeFilter: ["type"], attributeOldValue: true });
  for (const e of document.querySelectorAll('input[type="password"]')) everSensitive.add(e);

  // ---- pAI: the walk, the snapshot, resolve --------------------------------
  // Usable by a person, not only drawn: its ancestors not hidden, not
  // transparent, not inert, and at its centre the element itself, not
  // something laid over it (Beta).
  function usable(element) {
    const box = element.getBoundingClientRect();
    if (box.width < 1 || box.height < 1) return { shown: false };
    if (element.checkVisibility && !element.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return { shown: false };
    for (let e = element; e; e = e.parentElement) if (Number(getComputedStyle(e).opacity) < 0.05) return { shown: false };
    if (element.closest("[inert]")) return { shown: false };
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    const inView = x >= 0 && y >= 0 && x < innerWidth && y < innerHeight;
    let covered = false;
    if (inView) {
      const root = rootOf(element);
      const hit = (root && root.elementFromPoint ? root.elementFromPoint(x, y) : null) ?? element.ownerDocument.elementFromPoint(x, y);
      covered = !!hit && hit !== element && !element.contains(hit) &&
        !(element.labels && [...element.labels].some((l) => l.contains(hit)));
    }
    return { shown: true, covered, offscreen: !inView };
  }
  const isDisabled = (e) => e.disabled === true || e.getAttribute("aria-disabled") === "true" || !!e.closest("fieldset[disabled]");
  const isReadonly = (e) => e.readOnly === true || e.getAttribute("aria-readonly") === "true";
  // Open shadow roots and same-origin frames are walked; a frame the page's
  // origin cannot read is counted, never guessed at (Beta: card fields and code
  // boxes live in such frames).
  let skippedFrames = 0;
  function* walk(root) {
    for (const element of root.querySelectorAll("*")) {
      yield element;
      if (element.shadowRoot) yield* walk(element.shadowRoot);
      if (element instanceof HTMLIFrameElement || element instanceof HTMLFrameElement) {
        let inner = null;
        try { inner = element.contentDocument; } catch { inner = null; }
        if (inner && inner.documentElement) yield* walk(inner); else skippedFrames++;
      }
    }
  }
  const inLightDom = (e) => e.getRootNode() === document;
  const MAX_TARGETS = 300;
  let known = [], epoch = 0;                      // ref -> element, for the snapshot of this epoch only

  function snapshot() {
    known = []; epoch++; skippedFrames = 0;
    const targets = [];
    let more = false;
    for (const element of walk(document)) {
      if (!isActionable(element)) continue;
      const seen = usable(element);
      if (!seen.shown) continue;
      if (targets.length >= MAX_TARGETS) { more = true; break; }
      const role = roleOf(element), sensitive = isField(element) && isSensitive(element);
      const raw = nameOf(element);
      const box = element.getBoundingClientRect();
      // A sensitive field: a ref, nothing that says what it is or where it
      // sits, and nothing that finds it again in a later snapshot (Alpha,
      // Beta): no selectors, no name, no input type, no box, no filled.
      const target = sensitive ? { ref: known.length + 1, role: "textbox", sensitive: true } : {
        ref: known.length + 1, role, name: scrubName(raw), inputType: inputTypeOf(element), sensitive: false,
        selectors: selectorsOf(element, role, raw).filter((x) => clean(x.selector) && (x.by === "role" || x.by === "text" || inLightDom(element))),
        box: { x: Math.round(box.x), y: Math.round(box.y), width: Math.round(box.width), height: Math.round(box.height) } };
      if (!sensitive && isField(element) && element.type !== "checkbox" && element.type !== "radio")
        target.filled = element instanceof HTMLSelectElement ? element.selectedIndex > 0 : (element.value ?? element.textContent ?? "").length > 0;
      if (isDisabled(element)) target.disabled = true;
      if (!sensitive && isReadonly(element)) target.readonly = true;
      if (seen.covered) target.covered = true;
      if (seen.offscreen) target.offscreen = true;
      if (element.type === "checkbox" || element.type === "radio") target.checked = element.checked;
      known.push(element);
      targets.push(target);
    }
    return { epoch, url: scrubUrl(location.href), title: scrubName(document.title), authFlow: authFlowUrl(location.href),
      viewport: { width: innerWidth, height: innerHeight }, targets, truncated: more,
      frames: { skipped: skippedFrames } };
  }
  // A selector as the snapshot gives it: role=R[name="N"], text="T", or CSS in
  // the light DOM; or {epoch, ref} from one snapshot, refused once a newer one
  // was taken (Beta: a ref held across a re-render must not find whatever sits
  // at that index now).
  const unquote = (s) => s.slice(1, -1).replace(/\\"/g, '"').replace(/\\\\/g, "\\");
  function resolve(selector) {
    if (selector && typeof selector === "object") {
      if (selector.epoch !== epoch) return null;
      const e = known[selector.ref - 1];
      return e && e.isConnected ? e : null;
    }
    if (typeof selector !== "string") return null;
    let m = /^role=([a-z]+)\[name=(".*")\]$/.exec(selector);
    if (m) {
      const name = unquote(m[2]);
      const found = [...walk(document)].filter((e) => roleOf(e) === m[1] && nameOf(e) === name);
      return found.length === 1 ? found[0] : null;
    }
    m = /^text=(".*")$/.exec(selector);
    if (m) {
      const text = unquote(m[1]);
      const found = [...walk(document)].filter((e) => isActionable(e) && visibleText(e, MAX_TEXT_SELECTOR + 1) === text);
      return found.length === 1 ? found[0] : null;
    }
    try { const found = document.querySelectorAll(selector); return found.length === 1 ? found[0] : null; }
    catch { return null; }
  }
  function find(selectors) {
    for (const s of selectors) { const e = resolve(s); if (e) return e; }
    return null;
  }
  // The gate, judged again on the element itself at the moment of acting: the
  // snapshot's flags describe, they never permit (Alpha). null when typing is
  // allowed, else the reason.
  function mayType(selector) {
    const e = resolve(selector);
    if (!e) return "gone: that element is not on the page as it was; take a fresh look";
    if (!isField(e) || e.type === "checkbox" || e.type === "radio") return "not a field";
    if (isSensitive(e)) return "sensitive: filled only from the vault";
    if (isDisabled(e)) return "disabled";
    if (isReadonly(e)) return "read-only";
    // Keys are delivered to the focused element, and an overlay is no barrier
    // to that, so a field a person could not click is not typed into either
    // (Alpha, Delta).
    if (usable(e).covered) return "covered: something is over it on the page";
    return null;
  }

  // Where keys actually go: the focused element, through shadow roots and
  // same-origin frames. The gate describes delivery, not a proxy for it
  // (Alpha, Delta): typing focuses the field and confirms focus took, and the
  // browser calls focusedIs() again immediately before each dispatch, so focus
  // moved by a script, a modal or a timer in between stops the keys.
  function deepActive() {
    let a = document.activeElement;
    for (;;) {
      if (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
      else if (a && (a instanceof HTMLIFrameElement) && (() => { try { return a.contentDocument; } catch { return null; } })())
        a = a.contentDocument.activeElement;
      else return a;
    }
  }
  function focusedIs(selector) {
    const e = resolve(selector);
    return !!e && deepActive() === e;
  }
  function prepareTyping(selector) {
    const why = mayType(selector);
    if (why) return why;
    const e = resolve(selector);
    e.focus({ preventScroll: true });
    return deepActive() === e ? null : "focus did not take: something else holds it (a dialog, or the page moved it)";
  }

  window.__paiTargets = { snapshot, resolve, find, mayType, prepareTyping, focusedIs, isSensitive, version: 3,
    _test: { isGeneratedId, isGuidLike, stableHref, authFlowUrl, isOneTimeCodeField, roleOf, nameOf, scrubUrl } };
})();
