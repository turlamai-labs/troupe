#lang racket/base

;; The workspace skills library: a directory per skill holding a SKILL.md,
;; create/list/read/delete, the name and duplicate rules, and the
;; description parsed from front matter.

(require rackunit
         racket/file
         racket/list
         "skills.rkt")

(define root (make-temporary-file "troupe-skills-test-~a" 'directory))

(parameterize ([current-skills-dir root])

  ;; An empty library lists nothing.
  (check-equal? (list-workspace-skills) '())

  ;; A valid skill is created and read back with its markdown and the
  ;; description from the front matter block.
  (define writing-md
    "---\ndescription: Short, clear reports\n---\n\n# Writing\n\nKeep notes short.\n")
  (define created (create-workspace-skill! "writing" writing-md))
  (check-equal? (hash-ref created 'name) "writing")
  (check-equal? (hash-ref created 'description) "Short, clear reports")
  (check-equal? (hash-ref created 'markdown) writing-md)

  (define listed (list-workspace-skills))
  (check-equal? (length listed) 1)
  (check-equal? (hash-ref (first listed) 'name) "writing")
  (check-equal? (hash-ref (first listed) 'description) "Short, clear reports")
  (check-equal? (hash-ref (first listed) 'markdown) writing-md)

  (check-equal? (read-workspace-skill "writing") writing-md)
  (check-false (read-workspace-skill "missing"))

  ;; A second skill without front matter keeps an empty description.
  (create-workspace-skill! "reviewer" "# Reviewer\nCheck the diff.\n")
  (check-equal? (length (list-workspace-skills)) 2)
  (define reviewer
    (for/or ([s (in-list (list-workspace-skills))])
      (and (equal? (hash-ref s 'name) "reviewer") s)))
  (check-equal? (hash-ref reviewer 'description) "")

  ;; Invalid names are refused, including separators and uppercase.
  (define (skill-code thunk)
    (with-handlers ([exn:fail:skill? (lambda (e) (exn:fail:skill-code e))])
      (thunk)
      #f))
  (check-equal? (skill-code (lambda () (create-workspace-skill! "Bad Name" "x")))
                'bad-skill-name)
  (check-equal? (skill-code (lambda () (create-workspace-skill! "a/b" "x")))
                'bad-skill-name)
  (check-equal? (skill-code (lambda () (create-workspace-skill! "" "x")))
                'bad-skill-name)

  ;; Reusing an existing name is refused; an unknown delete is 404.
  (check-equal? (skill-code (lambda () (create-workspace-skill! "writing" "again")))
                'skill-exists)
  (check-equal? (skill-code (lambda () (delete-workspace-skill! "ghost")))
                'no-such-skill)

  ;; Deleting a skill removes it from the library.
  (delete-workspace-skill! "writing")
  (check-false (read-workspace-skill "writing"))
  (check-equal? (length (list-workspace-skills)) 1))

(delete-directory/files root)
