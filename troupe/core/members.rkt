#lang racket/base

;; A member is a long-lived agent in the troupe: a name, the engine it
;; thinks with, what it is doing right now, and the capabilities its owner
;; has switched on. This module is domain state only — it knows nothing
;; about the WebView, the CLI, MCP or the HTTP server. Every entry ends in
;; the operation table (troupe/core/ops.rkt), which reads this model.
;;
;; State meanings, shared by every surface (sidebar, header, watch list):
;;   idle     nothing to do, waiting for a message or a schedule
;;   working  a turn is running
;;   needs    the member asked the owner something and is waiting
;;   offline  the engine is not signed in / not installed
;;
;; State is live and never stored. What is stored is the part the owner
;; changes: name, engine, model, capabilities, description, instructions
;; and whether the member is archived. An archived member keeps its
;; conversations and leaves every list until it is restored.

(provide (struct-out member)
         member-state?
         member-states
         capability?
         capabilities
         default-members
         member->app-value
         member->record
         record->member
         member-change
         fresh-member-id
         members-needing-owner
         active-members
         current-members-file
         load-members
         save-members!)

(require json
         racket/file
         racket/path
         racket/string)

(struct member (id name engine model state capabilities description instructions [archived #:mutable])
  #:transparent
  #:guard
  (lambda (id name engine model state capabilities description instructions archived who)
    (for ([value (in-list (list id name engine model description instructions))]
          [label (in-list '("id" "name" "engine" "model" "description" "instructions"))])
      (unless (string? value)
        (raise-argument-error who (format "string for ~a" label) value)))
    (for ([value (in-list (list id name engine model))]
          [label (in-list '("id" "name" "engine" "model"))])
      (unless (positive? (string-length value))
        (raise-argument-error who (format "non-empty string for ~a" label) value)))
    (unless (memq state member-states)
      (raise-argument-error who "(or/c 'idle 'working 'needs 'offline)" state))
    (unless (and (list? capabilities) (andmap capability? capabilities))
      (raise-argument-error who "(listof capability?)" capabilities))
    (unless (boolean? archived)
      (raise-argument-error who "boolean?" archived))
    (values id name engine model state capabilities description instructions archived)))

(define member-states '(idle working needs offline))
(define (member-state? value) (and (memq value member-states) #t))

;; Capabilities an owner grants or withdraws per member. A call to a
;; capability that is switched off is refused by the Core, never by the
;; interface (policy.md「核心能力可被 agent 调用」).
(define capabilities '(background-tasks
                       schedules
                       ask-members
                       ask-user
                       artifacts
                       apps
                       write-skills
                       create-members
                       act-for-user))
(define (capability? value) (and (memq value capabilities) #t))

;; The members a fresh install starts with. Assistant is the built-in
;; operations member; the others are examples the owner can rename or
;; archive. The instructions are what the engine is told at the start of
;; every conversation.
(define (default-members)
  (list
   (member "assistant" "助理" "doubao" "doubao" 'needs
           '(background-tasks schedules ask-members ask-user artifacts write-skills)
           "运营：日程、日报、发布"
           "你负责日常运转：每个工作日早上整理前一天的进展；发布前检查测试结果，切换流量前必须等用户确认。文件统一放在 notes/ 目录。"
           #f)
   (member "reviewer" "Reviewer" "claude-code" "sonnet" 'working
           '(background-tasks artifacts)
           "代码评审与测试"
           "收到评审请求后只读代码并运行测试，不修改文件；结论写成通过、不通过或需要人决定，并说明依据。"
           #f)
   (member "scout" "Scout" "zcode" "glm" 'idle
           '(schedules ask-user artifacts write-skills)
           "调研：依赖、资料、对比"
           "查资料先找一手来源，结论附链接；找不到可靠来源就直说，不猜。"
           #f)
   (member "writer" "Writer" "codex" "gpt-5" 'offline
           '(ask-user artifacts)
           "文案与发布"
           "把文档改写给外部读者看；发布前给用户看一遍。"
           #f)))

;; The canonical wire value: string keys compared with equal?, JSON-shaped,
;; no Racket values.
(define (member->app-value m)
  (hash "id" (member-id m)
        "name" (member-name m)
        "engine" (member-engine m)
        "model" (member-model m)
        "state" (symbol->string (member-state m))
        "capabilities" (map symbol->string (member-capabilities m))
        "description" (member-description m)
        "instructions" (member-instructions m)
        "archived" (member-archived m)))

;; What is kept on disk: the parts the owner can change. State is live,
;; not stored. Keys are symbols because that is what jsexpr writes.
(define (member->record m)
  (hash 'id (member-id m)
        'name (member-name m)
        'engine (member-engine m)
        'model (member-model m)
        'capabilities (map symbol->string (member-capabilities m))
        'description (member-description m)
        'instructions (member-instructions m)
        'archived (member-archived m)))

;; A stored record back into a member; anything missing falls back to
;; the fresh-install member with the same id, then to idle. Records read
;; from disk carry symbol keys (json's reader), the wire ones strings.
;; A record written before the description field is read by its old key.
(define (record->member r [fallback #f])
  (define (get key [default #f])
    (if (hash? r)
        (hash-ref r (string->symbol key) (lambda () (hash-ref r key default)))
        default))
  (define (get-string key) (let ([v (get key)]) (and (string? v) v)))
  (define caps (let ([v (get "capabilities" '())])
                 (if (list? v) (filter capability? (map string->symbol (filter string? v))) '())))
  (define archived (let ([v (get "archived" #f)]) (and (boolean? v) v)))
  (member (or (get-string "id") (and fallback (member-id fallback)) "member")
          (or (get-string "name") (and fallback (member-name fallback)) "Member")
          (or (get-string "engine") (and fallback (member-engine fallback)) "doubao")
          (or (get-string "model") (and fallback (member-model fallback)) "")
          'idle
          caps
          (or (get-string "description") (get-string "role") (and fallback (member-description fallback)) "")
          (or (get-string "instructions") (and fallback (member-instructions fallback)) "")
          archived))

;; A member with some of the owner's settings changed. Each keyword
;; defaults to the member's own value.
(define (member-change m
                       #:name [name (member-name m)]
                       #:engine [engine (member-engine m)]
                       #:model [model (member-model m)]
                       #:capabilities [capabilities (member-capabilities m)]
                       #:description [description (member-description m)]
                       #:instructions [instructions (member-instructions m)]
                       #:archived [archived (member-archived m)])
  (member (member-id m) name engine model (member-state m)
          capabilities description instructions archived))

;; The id for a new member: the name as lower-case letters and digits
;; joined by dashes; a name with none of those gets "member". Existing
;; ids get a number suffix until the id is free.
(define (fresh-member-id name taken)
  (define base
    (let ([parts (regexp-match* #rx"[a-z0-9]+" (string-downcase name))])
      (if (null? parts) "member" (string-join parts "-"))))
  (let loop ([candidate base] [n 2])
    (if (ormap (lambda (t) (string=? t candidate)) taken)
        (loop (format "~a-~a" base n) (add1 n))
        candidate)))

(define (members-needing-owner members)
  (filter (lambda (m) (memq (member-state m) '(needs))) members))

(define (active-members members)
  (filter (lambda (m) (not (member-archived m))) members))

;; Where the roster lives; one file for the whole troupe. A parameter so
;; tests never touch the real file.
(define current-members-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "members.json")))

;; The stored roster, or #f when nothing was stored yet or the file is
;; unreadable (the caller then starts from the defaults).
(define (load-members)
  (define file (current-members-file))
  (and (file-exists? file)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define j (string->jsexpr (file->string file)))
         (and (list? j)
              (for/list ([r (in-list j)] #:when (hash? r))
                (record->member r (for/first ([d (in-list (default-members))]
                                               #:when (equal? (hash-ref r 'id #f) (member-id d)))
                                     d)))))))

;; Writes the roster; a short write cannot happen because the file is
;; replaced whole after the new content is complete.
(define (save-members! members)
  (define file (current-members-file))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (map member->record members)))))
  (rename-file-or-directory tmp file #t))
