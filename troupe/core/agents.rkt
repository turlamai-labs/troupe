#lang racket/base

;; An agent is a long-lived member of the troupe: a name, the engine it
;; thinks with and what it is doing right now. This module is domain
;; state only — it knows nothing about the WebView, the CLI, MCP or the
;; HTTP server. Every entry ends in the operation table
;; (troupe/core/ops.rkt), which reads this model.
;;
;; State meanings, shared by every surface (sidebar, header, watch list):
;;   idle     nothing to do, waiting for a message or a schedule
;;   working  a turn is running
;;   needs    the agent asked the owner something and is waiting
;;   offline  the engine is not signed in / not installed
;;
;; State is live and never stored. What is stored is the part the owner
;; changes: name, engine, model, description, instructions and whether
;; the agent is archived. An archived agent keeps its conversations and
;; leaves every list until it is restored.
;;
;; An agent carries no capability list: permissions for files and
;; commands follow the engine's own settings (turlamai-labs/troupe#3).

(provide agent
         agent?
         agent-id
         agent-name
         agent-engine
         agent-model
         agent-state
         agent-description
         agent-instructions
         agent-archived
         agent-skills
         agent-state?
         agent-states
         default-agents
         default-engine
         agent->app-value
         agent->record
         record->agent
         agent-change
         fresh-agent-id
         agents-needing-owner
         active-agents
         current-agents-file
         load-agents
         save-agents!)

(require json
         racket/file
         racket/list
         racket/path
         racket/string
         "memory.rkt")

(struct agent-t (id name engine model state description instructions [archived #:mutable] skills)
  #:transparent
  #:constructor-name make-agent
  #:guard
  (lambda (id name engine model state description instructions archived skills who)
    (for ([value (in-list (list id name engine model description instructions))]
          [label (in-list '("id" "name" "engine" "model" "description" "instructions"))])
      (unless (string? value)
        (raise-argument-error who (format "string for ~a" label) value)))
    (for ([value (in-list (list id name engine model))]
          [label (in-list '("id" "name" "engine" "model"))])
      (unless (positive? (string-length value))
        (raise-argument-error who (format "non-empty string for ~a" label) value)))
    (unless (memq state agent-states)
      (raise-argument-error who "(or/c 'idle 'working 'needs 'offline)" state))
    (unless (boolean? archived)
      (raise-argument-error who "boolean?" archived))
    (unless (list? skills)
      (raise-argument-error who "list of skill names" skills))
    (for ([skill (in-list skills)])
      (unless (and (string? skill) (positive? (string-length skill)))
        (raise-argument-error who "non-empty skill name" skill)))
    (unless (= (length (remove-duplicates skills)) (length skills))
      (raise-argument-error who "skill names without duplicates" skills))
    (values id name engine model state description instructions archived skills)))

;; Public constructor: skills defaults to the empty list so records and
;; callers written before skills existed still construct an agent.
(define (agent id name engine model state description instructions archived [skills '()])
  (make-agent id name engine model state description instructions archived skills))

;; Public accessor names kept stable; the internal struct id is separate
;; so the optional-arg wrapper does not collide with the struct binding.
(define (agent? m) (agent-t? m))
(define (agent-id m) (agent-t-id m))
(define (agent-name m) (agent-t-name m))
(define (agent-engine m) (agent-t-engine m))
(define (agent-model m) (agent-t-model m))
(define (agent-state m) (agent-t-state m))
(define (agent-description m) (agent-t-description m))
(define (agent-instructions m) (agent-t-instructions m))
(define (agent-archived m) (agent-t-archived m))
(define (agent-skills m) (agent-t-skills m))
(define (set-agent-archived! m v) (set-agent-t-archived! m v))

(define agent-states '(idle working needs offline))
(define (agent-state? value) (and (memq value agent-states) #t))

;; The agent a fresh install starts with. Assistant is the built-in
;; operations agent, on Claude Code: the standard engine, driven first
;; on a real machine (any model can sit behind it through a local
;; gateway such as Magpie). The owner adds the rest. The instructions
;; are what the engine is told at the start of every conversation.
;; "default" leaves the model to the engine's own settings.
(define default-engine "claude-code")

(define (default-agents)
  (list
   (agent "assistant" "助理" default-engine "default" 'idle
          "运营：日程、日报、发布"
          "你负责日常运转：每个工作日早上整理前一天的进展；发布前检查测试结果，切换流量前必须等用户确认。文件统一放在 notes/ 目录。"
          #f)))

;; The canonical wire value: string keys compared with equal?, JSON-shaped,
;; no Racket values.
(define (agent->app-value m)
  (hash "id" (agent-id m)
        "name" (agent-name m)
        "engine" (agent-engine m)
        "model" (agent-model m)
        "state" (symbol->string (agent-state m))
        "description" (agent-description m)
        "instructions" (agent-instructions m)
        "memory" (path->string (agent-memory-dir (agent-id m)))
        "skills" (agent-skills m)
        "archived" (agent-archived m)))

;; What is kept on disk: the parts the owner can change. State is live,
;; not stored. Keys are symbols because that is what jsexpr writes.
(define (agent->record m)
  (hash 'id (agent-id m)
        'name (agent-name m)
        'engine (agent-engine m)
        'model (agent-model m)
        'description (agent-description m)
        'instructions (agent-instructions m)
        'skills (agent-skills m)
        'archived (agent-archived m)))

;; A stored record back into an agent; anything missing falls back to
;; the fresh-install agent with the same id, then to idle. Records read
;; from disk carry symbol keys (json's reader), the wire ones strings.
;; A record written before the description field is read by its old key;
;; one written before agents were renamed is read from members.json.
(define (record->agent r [fallback #f])
  (define (get key [default #f])
    (if (hash? r)
        (hash-ref r (string->symbol key) (lambda () (hash-ref r key default)))
        default))
  (define (get-string key) (let ([v (get key)]) (and (string? v) v)))
  (define archived (let ([v (get "archived" #f)]) (and (boolean? v) v)))
  (define stored-model (or (get-string "model") (and fallback (agent-model fallback)) ""))
  (define model (if (string=? stored-model "") "default" stored-model))
  (define raw-skills (get "skills"))
  (define skills (if (list? raw-skills) (filter string? raw-skills) '()))
  (agent (or (get-string "id") (and fallback (agent-id fallback)) "agent")
          (or (get-string "name") (and fallback (agent-name fallback)) "Agent")
          (or (get-string "engine") (and fallback (agent-engine fallback)) default-engine)
          model
          'idle
          (or (get-string "description") (get-string "role") (and fallback (agent-description fallback)) "")
          (or (get-string "instructions") (and fallback (agent-instructions fallback)) "")
          archived
          skills))

;; An agent with some of the owner's settings changed. Each keyword
;; defaults to the agent's own value.
(define (agent-change m
                       #:name [name (agent-name m)]
                       #:engine [engine (agent-engine m)]
                       #:model [model (agent-model m)]
                       #:description [description (agent-description m)]
                       #:instructions [instructions (agent-instructions m)]
                       #:archived [archived (agent-archived m)]
                       #:skills [skills (agent-skills m)])
  (agent (agent-id m) name engine model (agent-state m)
         description instructions archived skills))

;; The id for a new agent: the name as lower-case letters and digits
;; joined by dashes; a name with none of those gets "agent". Existing
;; ids get a number suffix until the id is free.
(define (fresh-agent-id name taken)
  (define base
    (let ([parts (regexp-match* #rx"[a-z0-9]+" (string-downcase name))])
      (if (null? parts) "agent" (string-join parts "-"))))
  (let loop ([candidate base] [n 2])
    (if (member candidate taken)
        (loop (format "~a-~a" base n) (add1 n))
        candidate)))

(define (agents-needing-owner agents)
  (filter (lambda (m) (memq (agent-state m) '(needs))) agents))

(define (active-agents agents)
  (filter (lambda (m) (not (agent-archived m))) agents))

;; Where the roster lives; one file for the whole troupe. A parameter so
;; tests never touch the real file.
(define current-agents-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "agents.json")))

;; The file a record written before the rename lives in, next to the
;; current one; it is read once, and the next save writes the current
;; file only.
(define (previous-agents-file)
  (build-path (path-only (current-agents-file)) "members.json"))

;; The stored roster, or #f when nothing was stored yet or the file is
;; unreadable (the caller then starts from the defaults).
(define (load-agents)
  (define file (if (file-exists? (current-agents-file)) (current-agents-file) (previous-agents-file)))
  (and (file-exists? file)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define j (string->jsexpr (file->string file)))
         (and (list? j)
              (for/list ([r (in-list j)] #:when (hash? r))
                (record->agent r (for/first ([d (in-list (default-agents))]
                                               #:when (equal? (hash-ref r 'id #f) (agent-id d)))
                                     d)))))))

;; Writes the roster; a short write cannot happen because the file is
;; replaced whole after the new content is complete.
(define (save-agents! agents)
  (define file (current-agents-file))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (map agent->record agents)))))
  (rename-file-or-directory tmp file #t))
