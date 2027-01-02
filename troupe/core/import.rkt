#lang racket/base

;; Conversations another Troupe installation sent over the import API. A
;; conversation is taken in only when the signed-in account has no record
;; of it yet; entries are appended in order, title and archive state are
;; restored, and the local agent id on each entry is remapped to a server
;; agent with the same name. An agent with no name match loses its agent
;; field. This module is domain state only: it reads and writes history
;; through history.rkt and knows nothing about HTTP.

(provide import-conversations!)

(require racket/file
         racket/string
         "agents.rkt"
         "history.rkt")

;; JSON arrives with either symbol or string keys depending on the carrier;
;; read both spellings.
(define (ref h k [default #f])
  (if (hash? h)
      (hash-ref h k (lambda ()
                      (hash-ref h (if (string? k) (string->symbol k) (symbol->string k)) default)))
      default))

;; The roster of the current account: stored agents, else the fresh-install
;; defaults, the same fallback the rest of the Core uses.
(define (server-roster) (or (load-agents) (default-agents)))

;; A server agent id whose name matches `name`, else #f.
(define (agent-id-by-name name)
  (and (string? name) (non-empty-string? name)
       (for/or ([m (in-list (server-roster))]
                #:when (equal? (agent-name m) name))
         (agent-id m))))

;; Does the current account already have a record for this conversation?
;; A history that loads empty but left a file (an interrupted write) still
;; counts as present, so a re-import never splices into it.
(define (conversation-present? id)
  (or (pair? (history-load id))
      (file-exists? (build-path (current-history-dir) id "history.jsonl"))))

;; Drop the wire-only helper field and map the entry's agent to the
;; server-side id of the agent with the same name. An entry names its own
;; agent; the conversation's agentName is the fallback when an entry has
;; none. A name with no match on the server drops the agent field. The
;; entry arrives already normalized to symbol keys by keys->symbols.
(define (remap-entry entry fallback-name)
  (define name (or (hash-ref entry 'agentName #f) fallback-name))
  (define cleaned (hash-remove entry 'agentName))
  (define mapped (agent-id-by-name name))
  (if mapped
      (hash-set cleaned 'agent mapped)
      (hash-remove cleaned 'agent)))

;; JSON hands every key over as a string; the Core's history appender
;; speaks symbol keys, so convert recursively before appending.
(define (keys->symbols v)
  (cond [(hash? v) (for/hasheq ([(k x) (in-hash v)])
                     (values (if (string? k) (string->symbol k) k) (keys->symbols x)))]
        [(list? v) (map keys->symbols v)]
        [else v]))

;; Imports one conversation. Answers (list 'imported id) or
;; (list 'skipped id). An id that is not a valid conversation id is
;; skipped, never written to the filesystem.
(define (import-one! conv)
  (define id (ref conv "id"))
  (cond
    [(not (conversation-id? id)) (list 'skipped id)]
    [(conversation-present? id) (list 'skipped id)]
    [else
     (define entries (ref conv "history" '()))
     (define agent-name (ref conv "agentName"))
     (for ([e (in-list (if (list? entries) entries '()))])
       (when (hash? e)
         (history-append! id (remap-entry (keys->symbols e) agent-name))))
     (define title (ref conv "title"))
     (when (string? title)
       (define trimmed (string-trim title))
       (unless (string=? trimmed "") (history-rename! id trimmed)))
     (define archived (ref conv "archived" #f))
     (history-archive! id (and (boolean? archived) archived))
     (list 'imported id)]))

;; Imports the conversations sent from another installation. Answers
;; (hash 'imported n 'skipped (list ids)): imported is the count taken in,
;; skipped the ids the account already had (or could not be imported).
(define (import-conversations! conversations)
  (define-values (imported skipped)
    (for/fold ([imported 0] [skipped '()])
              ([conv (in-list (if (list? conversations) conversations '()))])
      (define id (ref conv "id"))
      (define-values (n ids)
        (if (eq? (car (import-one! conv)) 'imported)
            (values 1 skipped)
            (values 0 (cons (or id "") skipped))))
      (values (+ imported n) ids)))
  (hash 'imported imported 'skipped (reverse skipped)))
