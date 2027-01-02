#lang racket/base

;; Agent record shape: skills round-trip through JSON, a record written
;; before skills existed loads an empty list, an empty model falls back to
;; "default", and the constructor rejects invalid skill names.

(require json
         rackunit
         racket/file
         racket/list
         "agents.rkt")

(define root (make-temporary-file "troupe-agents-test-~a" 'directory))
(define agents-file (build-path root "agents.json"))

(parameterize ([current-agents-file agents-file])

  ;; Skills round-trip through the roster file.
  (define made (agent "writer" "Writer" "claude-code" "sonnet" 'idle
                      "文案" "" #f '("writing" "reviewing")))
  (save-agents! (list made))
  (define loaded (load-agents))
  (check-equal? (length loaded) 1)
  (check-equal? (agent-skills (first loaded)) '("writing" "reviewing"))
  (check-equal? (agent-model (first loaded)) "sonnet")

  ;; A record written before skills existed loads an empty skill list; an
  ;; empty or missing model falls back to "default".
  (define legacy
    (list (hasheq 'id "legacy" 'name "Legacy" 'engine "zcode"
                  'description "" 'instructions "" 'archived #f)))
  (with-output-to-file agents-file
    (lambda () (display (jsexpr->string legacy)))
    #:exists 'replace)
  (define migrated (load-agents))
  (check-equal? (agent-skills (first migrated)) '())
  (check-equal? (agent-model (first migrated)) "default")

  ;; A record with an empty model string also normalizes to "default".
  (define empty-model
    (list (hasheq 'id "plain" 'name "Plain" 'engine "doubao" 'model ""
                  'description "" 'instructions "" 'archived #f)))
  (with-output-to-file agents-file
    (lambda () (display (jsexpr->string empty-model)))
    #:exists 'replace)
  (check-equal? (agent-model (first (load-agents))) "default")

  ;; The constructor rejects a non-empty duplicate skill list and an
  ;; empty skill name.
  (define (guard-fails thunk)
    (with-handlers ([exn:fail:contract? (lambda (_) #t)]) (thunk) #f))
  (check-true (guard-fails
               (lambda () (agent "d" "D" "zcode" "default" 'idle "" "" #f
                                 '("same" "same")))))
  (check-true (guard-fails
               (lambda () (agent "e" "E" "zcode" "default" 'idle "" "" #f
                                 '(""))))))

(delete-directory/files root)
