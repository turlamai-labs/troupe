#lang racket/base
;; Conversation records: naming, archiving, deleting for good, and the
;; refusal of a conversation id that is not one path segment.
(require rackunit
         racket/file
         "../troupe/core/history.rkt")

(define root (make-temporary-file "troupe-history-~a" 'directory))
(define trash '())

(define (cleanup)
  (with-handlers ([exn:fail? void]) (delete-directory/files root)))

(with-handlers ([exn:fail? (lambda (e) (cleanup) (raise e))])
  (parameterize ([current-history-dir root])
    ;; Two conversations, one named by the owner.
    (history-append! "c1" (hash 'type "user" 'text "帮我写周报" 'engine "codex" 'agent "assistant"))
    (history-append! "c1" (hash 'type "assistant" 'text "好的"))
    (history-append! "c2" (hash 'type "user" 'text "另一个问题" 'engine "codex" 'agent "reviewer"))
    (check-equal? (history-conversations) '("c2" "c1"))
    (check-equal? (hash-ref (history-summary "c1") 'title) "帮我写周报")
    (check-equal? (history-rename! "c1" "  周报草稿 ") "周报草稿")
    (check-equal? (hash-ref (history-summary "c1") 'title) "周报草稿")
    (check-equal? (history-rename! "c1" "  ") "")
    (check-equal? (hash-ref (history-summary "c1") 'title) "帮我写周报")

    ;; Archive keeps everything and marks the summary; restore clears it.
    (check-false (hash-ref (history-summary "c1") 'archived))
    (check-true (history-archive! "c1"))
    (check-true (hash-ref (history-summary "c1") 'archived))
    (check-equal? (length (history-load "c1")) 2)
    (check-false (history-archive! "c1" #f))
    (check-false (hash-ref (history-summary "c1") 'archived))
    (check-false (file-exists? (build-path root "c1" "archived")))

    ;; Deleting is for good: the directory is gone, nothing kept.
    (check-true (history-delete! "c2"))
    (check-false (directory-exists? (build-path root "c2")))
    (check-false (history-delete! "c2"))
    (check-equal? (history-conversations) '("c1"))

    ;; An id with a separator or ".." is refused before the filesystem
    ;; is touched: the neighbours of the history directory stay.
    (define outside (make-temporary-file "troupe-outside-~a" 'directory))
    (set! trash outside)
    (with-output-to-file (build-path outside "keep") (lambda () (display "x")))
    (define outside-file (build-path outside "keep"))
    (define sentinel (build-path (find-system-path 'temp-dir) "troupe-sentinel"))
    (with-output-to-file sentinel (lambda () (display "x")))
    (define operations
      (list history-delete!
            (lambda (c) (history-archive! c))
            (lambda (c) (history-rename! c "t"))))
    (for ([bad (in-list '(".." "../x" "a/b" "a\\b" "" "." "x y"))]
          [o (in-list operations)])
      (check-exn exn:fail:contract? (lambda () (o bad))))
    (check-true (file-exists? sentinel))
    (check-true (file-exists? outside-file))
    (delete-file sentinel)
    (delete-directory/files outside))
  (cleanup))
