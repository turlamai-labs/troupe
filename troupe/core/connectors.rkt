#lang racket/base

;; MCP servers the owner registered, handed to every engine that speaks
;; ACP when a session opens. Stored as one JSON file under the Troupe
;; preferences directory; the page edits the whole list at once.

(require json
         racket/file
         racket/path
         racket/string)

(provide (struct-out connector)
         current-connectors-file
         load-connectors
         save-connectors!
         connector-value
         connectors->mcp
         mcp-stdio-spec)

;; A connector: name, the command to start it (stdio transport) and its
;; arguments. An http connector has a url instead of a command.
(struct connector (name command args url) #:transparent)

(define current-connectors-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "connectors.json")))

;; The wire value of one connector (string keys, JSON-shaped).
(define (connector-value c)
  (hash "name" (connector-name c)
        "command" (connector-command c)
        "args" (connector-args c)
        "url" (connector-url c)))

;; A wire or stored record into a connector. Records read from disk carry
;; symbol keys (jsexpr's reader), the wire ones strings; both are read.
(define (record->connector r)
  (define (get key [default #f])
    (if (hash? r)
        (hash-ref r (string->symbol key) (lambda () (hash-ref r key default)))
        default))
  (define (get-string key) (define v (get key)) (and (string? v) v))
  (define args (let ([v (get "args" '())]) (if (list? v) (filter string? v) '())))
  (connector (or (get-string "name") "mcp")
             (or (get-string "command") "")
             args
             (or (get-string "url") "")))

;; The stored list, or empty when nothing was stored or the file is
;; unreadable. Records without a command and without a url are skipped:
;; there is nothing to start.
(define (load-connectors)
  (define file (current-connectors-file))
  (with-handlers ([exn:fail? (lambda (_) '())])
    (define j (and (file-exists? file) (string->jsexpr (file->string file))))
    (if (list? j)
        (filter (lambda (c) (or (non-empty-string? (connector-command c))
                                (non-empty-string? (connector-url c))))
                (map record->connector (filter hash? j)))
        '())))

;; Replaces the stored list. Values come from the wire, so they are
;; read like records first; a wrong shape is refused before writing.
(define (save-connectors! values)
  (define connectors
    (for/list ([v (in-list values)])
      (unless (hash? v) (raise-argument-error 'save-connectors! "(listof hash?)" values))
      (record->connector v)))
  (define file (current-connectors-file))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda ()
      (display (jsexpr->string
                (map (lambda (c) (hasheq 'name (connector-name c)
                                        'command (connector-command c)
                                        'args (connector-args c)
                                        'url (connector-url c)))
                     connectors)))))
  (rename-file-or-directory tmp file #t)
  connectors)

;; The session/new mcpServers entry in the shape Doubao 2.40 validates
;; (verified against the engine): {name, command, args, env: []}, env
;; being a list of {name, value}. Doubao 2.40 accepts no http server
;; ("Only stdio MCP servers are supported"); the http entry is still
;; sent in its own form for an engine that does.
(define (connectors->mcp connectors)
  (for/list ([c (in-list connectors)])
    (if (non-empty-string? (connector-url c))
        (hasheq 'name (connector-name c) 'type "http" 'url (connector-url c) 'headers '())
        (mcp-stdio-spec (connector-name c) (connector-command c) (connector-args c)))))

;; One stdio server in the shape above; used for the owner's connectors
;; and for Troupe's own server.
(define (mcp-stdio-spec name command args [env '()])
  (hasheq 'name name 'command command 'args args
          'env (for/list ([pair (in-list env)])
                 (hasheq 'name (car pair) 'value (cdr pair)))))
