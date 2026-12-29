#lang racket/base

;; An agent's memory and skills: directories beside the roster, created
;; on demand with an empty index; the variables and the notice an
;; engine gets for them.

(require rackunit
         racket/file
         racket/string
         "memory.rkt")

(define root (make-temporary-file "troupe-memory-test-~a" 'directory))

(parameterize ([current-agents-dir root])
  (check-equal? (agent-environment "codex" "writer") '())
  (check-equal? (agent-environment "claude-code" "writer")
                (list (cons "CLAUDE_COWORK_MEMORY_PATH_OVERRIDE"
                            (path->string (build-path root "writer" "memory")))))
  ;; Named once, the directories exist, with an index to read.
  (check-true (directory-exists? (agent-memory-dir "writer")))
  (check-true (directory-exists? (agent-skills-dir "writer")))
  (check-true (file-exists? (build-path (agent-memory-dir "writer") "MEMORY.md")))
  ;; Naming them again keeps what was written there.
  (display-to-file "- [Owner](owner.md) — prefers short answers\n"
                   (build-path (agent-memory-dir "writer") "MEMORY.md") #:exists 'replace)
  (agent-dirs-ensure! "writer")
  (check-regexp-match #rx"short answers" (file->string (build-path (agent-memory-dir "writer") "MEMORY.md")))

  ;; Claude Code is told about skills only; the others about both.
  (define claude (agent-notice "claude-code" "writer"))
  (check-false (regexp-match? #rx"MEMORY" claude))
  (check-regexp-match (regexp-quote (path->string (agent-skills-dir "writer"))) claude)
  (define codex (agent-notice "codex" "writer"))
  (check-regexp-match (regexp-quote (path->string (agent-memory-dir "writer"))) codex)
  (check-regexp-match (regexp-quote (path->string (agent-skills-dir "writer"))) codex)
  (check-true (non-empty-string? (string-trim codex))))
