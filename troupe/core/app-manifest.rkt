#lang racket/base

;; An application's self-description: `troupe.json` at its root, as
;; Octopus's `octopus.json`. It says which pages a link may open
;; (`links`, with `navigate`), and which tools an agent may call on the
;; app's backend (`tools`, each with an endpoint under api/).
;;
;; Read live from the app's directory every time, never kept on the
;; record: a manifest the owning agent edits in a build turn is the one
;; the next call sees. A missing or damaged manifest is the empty one,
;; never an error, and one bad entry never hides the good ones.

(require json
         racket/format
         racket/set
         racket/string)

(provide (struct-out app-tool)
         (struct-out app-link)
         (struct-out app-manifest)
         manifest-name
         read-manifest
         parse-manifest
         target-valid?
         endpoint-valid?
         tool-name-valid?
         validate-arguments
         max-tools)

(struct app-tool (name description input-schema endpoint view) #:transparent)
(struct app-link (target describe) #:transparent)
(struct app-manifest (links navigate tools) #:transparent)

(define manifest-name "troupe.json")

;; A manifest is a few hundred bytes; anything this large is not one.
(define max-manifest-bytes (* 64 1024))
;; A schema small enough to sit in every turn's tool list.
(define max-tools 8)
(define max-tool-description 1024)
(define max-tool-schema-bytes (* 8 1024))

(define (empty-manifest) (app-manifest '() #f '()))

;; ---------- links -----------------------------------------------------------------------

(define forbidden-chars
  (list->set (append (for/list ([i (in-range 32)]) (integer->char i)) (list (integer->char 127) #\\))))
(define scheme-pattern #px"^[A-Za-z][A-Za-z0-9+.-]*:")

;; A link's target is shown in the conversation and becomes an iframe
;; URL: app-relative only (a fragment, a query or a relative path that
;; stays inside the app), never absolute, never another origin, never
;; one of the server's own prefixes.
(define (target-valid? target)
  (define t (string-trim (or target "")))
  (define path (car (regexp-split #rx"[#?]" t)))
  (and (positive? (string-length t))
       (not (for/or ([c (in-string t)]) (set-member? forbidden-chars c)))
       (not (string-prefix? t "/"))
       (not (regexp-match? scheme-pattern path))
       (safe-path? path)
       (not (reserved? path))))

(define (safe-path? path)
  (define p (string-trim (bytes->string/utf-8 (regexp-replace* #rx"%2e" (string->bytes/utf-8 path) "."))))
  (define segments (string-split p "/" #:trim? #t))
  (and (not (string-prefix? p "/"))
       (not (for/or ([seg (in-list segments)]) (or (string=? seg "..") (string=? seg "\\"))))))

(define (reserved? path)
  (define lower (string-downcase path))
  (or (string-prefix? lower "api/") (string-prefix? lower "agent/") (string-prefix? lower "octopus/")
      (string-prefix? lower "troupe/")
      (member lower '("api" "agent" "octopus" "troupe"))))

;; ---------- tools -----------------------------------------------------------------------

;; A name a model can type, as an MCP tool's is.
(define (tool-name-valid? name)
  (and (string? name) (regexp-match? #px"^[a-z][a-z0-9_]{0,31}$" name) #t))

;; A tool's endpoint: a path under the app's own backend (api/...),
;; with no query or fragment, that stays inside it.
(define (endpoint-valid? endpoint)
  (define e (string-trim (or endpoint "")))
  (and (positive? (string-length e))
       (not (for/or ([c (in-string e)]) (set-member? forbidden-chars c)))
       (not (string-contains? e "?")) (not (string-contains? e "#"))
       (not (string-prefix? e "/"))
       (not (regexp-match? scheme-pattern e))
       (string-prefix? e "api/")
       (not (string=? e "api/"))
       (safe-path? (substring e 4))))

(define (object-schema? schema)
  (and (hash? schema) (equal? (hget schema "type") "object")))

;; A key is looked up by symbol (the JSON reader's way) or by string
;; (a hash built by hand); equal, not eq, so either kind of hash works.
(define (hget h k [d #f])
  (if (not (hash? h))
      d
      (let ([sym (if (string? k) (string->symbol k) k)])
        (or (for/first ([(key v) (in-hash h)] #:when (or (eq? key sym) (equal? key k))) v)
            d))))

(define (parse-tool entry)
  (and (hash? entry)
       (let* ([name (hget entry "name")]
              [description (hget entry "description")]
              [schema (hget entry "input_schema" (hash 'type "object" 'properties (hash)))]
              [endpoint (hget entry "endpoint")]
              [view (hget entry "view")]
              [page (and (hash? view) (hget view "page"))])
         (define (entry-valid?)
           (and (tool-name-valid? name)
                (string? description) (positive? (string-length (string-trim description)))
                (<= (string-length description) max-tool-description)
                (object-schema? schema)
                (<= (string-length (jsexpr->string (normalize-keys schema))) max-tool-schema-bytes)
                (string? endpoint) (endpoint-valid? endpoint)))
         (define (view-valid?)
           (let ([page (and (hash? view) (hget view "page"))])
             (or (not view)
                 (and (string? page) (target-valid? page)
                      (regexp-match? #px"(?i:[.]html?)$" page)
                      (not (string-contains? page "?")) (not (string-contains? page "#"))))))
         (and (entry-valid?)
              (view-valid?)
              (app-tool name (string-trim description) (normalize-keys schema) (string-trim endpoint)
                        (and (hash? view) (hget view "page")))))))

;; JSON comes in with string keys; the rest of the Core uses symbols.
(define (normalize-keys v)
  (cond [(hash? v) (for/hasheq ([(k x) (in-hash v)])
                     (values (if (string? k) (string->symbol k) k) (normalize-keys x)))]
        [(list? v) (map normalize-keys v)]
        [else v]))

;; A small part of JSON Schema, enough for a tool's arguments: type,
;; required, properties, items, enum. Anything else is not checked.
(define (validate-arguments schema arguments)
  (if (not (hash? arguments))
      "arguments must be an object"
      (let ([problem (schema-problem schema arguments "arguments")])
        (and problem (format "arguments do not match the tool's input schema: ~a" problem)))))

;; The first thing wrong with `v` against `s`, or #f.
(define (schema-problem s v where)
  (and (hash? s)
       (let ([type (hash-ref s 'type #f)])
         (cond
           [(and type (not (type-matches? type v))) (format "~a should be ~a" where type)]
           [(let ([p (required-problem s v where)]) (and p p)) => values]
           [(let ([p (properties-problem s v where)]) (and p p)) => values]
           [(let ([p (items-problem s v where)]) (and p p)) => values]
           [(hash-ref s 'enum #f)
            (if (member v (hash-ref s 'enum) equal?) #f (format "~a should be one of ~a" where (hash-ref s 'enum)))]
           [else #f]))))

;; Whether `v` has the key, spelled either way.
(define (has? v k)
  (not (eq? (hget v k 'missing) 'missing)))

(define (required-problem s v where)
  (and (hash? v) (hash-ref s 'required #f)
       (let* ([required (hash-ref s 'required '())]
              [missing (for/list ([r (in-list required)]
                                  #:unless (has? v r))
                         r)])
         (and (pair? missing) (format "~a is missing ~a" where (string-join (map ~a missing) ", "))))))

(define (properties-problem s v where)
  (and (hash? v) (hash-ref s 'properties #f)
       (for/or ([(k sub) (in-hash (hash-ref s 'properties (hash)))]
                #:when (has? v k))
         (or (schema-problem sub (hget v k) (format "~a.~a" where k)) #f))))

(define (items-problem s v where)
  (and (list? v) (hash-ref s 'items #f)
       (for/or ([item (in-list v)])
         (or (schema-problem (hash-ref s 'items) item (format "~a[]" where)) #f))))

(define (type-matches? type v)
  (cond [(list? type) (for/or ([t (in-list type)]) (type-matches? t v))]
        [else
         (case type
           [("object") (hash? v)]
           [("array") (list? v)]
           [("string") (string? v)]
           [("integer") (exact-integer? v)]
           [("number") (number? v)]
           [("boolean") (boolean? v)]
           [("null") (eq? v 'null)]
           [else #t])]))

;; ---------- the file ---------------------------------------------------------------------

;; The manifest in decoded JSON, keeping every part that is valid.
(define (parse-manifest raw)
  (if (not (hash? raw))
      (empty-manifest)
      (app-manifest
       (for/list ([entry (in-list (hget raw "links" '()))]
                  #:do [(define target (and (hash? entry) (hget entry "target")))]
                  #:when (and (string? target) (target-valid? target)))
         (app-link target
                   (let ([describe (hget entry "describe")]) (if (string? describe) describe ""))))
         (let ([nav (hget raw "navigate")])
           (and (member nav '("hash" "message")) nav))
       (let loop ([entries (hget raw "tools" '())]
                  [kept '()])
         (cond [(or (null? entries) (>= (length kept) max-tools)) (reverse kept)]
               [else
                (define tool (parse-tool (car entries)))
                (loop (cdr entries)
                      (if (and tool (not (member (app-tool-name tool) (map app-tool-name kept))))
                          (cons tool kept)
                          kept))])))))

;; The app's troupe.json in the directory `dir`, or the empty manifest
;; when it has none or one that cannot be read as one.
(define (read-manifest dir)
  (define p (and dir (build-path dir manifest-name)))
  (cond [(not (and p (file-exists? p))) (empty-manifest)]
        [(> (file-size p) max-manifest-bytes) (empty-manifest)]
        [else
         (with-handlers ([exn:fail? (lambda (_) (empty-manifest))])
           (parse-manifest (with-input-from-file p (lambda () (read-json)))))]))
