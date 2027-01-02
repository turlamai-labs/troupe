#lang racket/base

;; The workspace skills library: a directory per skill holding a SKILL.md and
;; supporting files, create/list/read/rename/delete, the name and duplicate
;; rules, the description parsed from front matter, the upload guards, and the
;; dispatch file reader.

(require rackunit
         racket/file
         racket/list
         net/base64
         "skills.rkt")

(define (skill-code thunk)
  (with-handlers ([exn:fail:skill? (lambda (e) (exn:fail:skill-code e))])
    (thunk)
    #f))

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

;; ---------- multi-file skills -----------------------------------------------------

(define root2 (make-temporary-file "troupe-skills-test2-~a" 'directory))

(define (entry path bytes) (hasheq 'path path 'bytes bytes))

(define helper-md
  (string->bytes/utf-8 "---\nname: helper\ndescription: A helper skill\n---\n# Helper\n"))

(define helper-entries
  (list (entry "SKILL.md" helper-md)
        (entry "scripts/run.rkt" (string->bytes/utf-8 "#lang racket/base\n"))
        (entry "references/notes.md" (string->bytes/utf-8 "notes"))
        (entry "assets/logo.bin" #"\xff\xfe\0binary")))

(parameterize ([current-skills-dir root2])

  ;; A multi-file skill is stored under its directory and listed with the
  ;; file count, the scripts flag and the total byte count.
  (define rec (create-workspace-skill-entries! "helper" helper-entries))
  (check-equal? (hash-ref rec 'name) "helper")
  (check-equal? (hash-ref rec 'files) 4)
  (check-true (hash-ref rec 'scripts))
  (check-equal? (hash-ref rec 'bytes)
                (apply + (map (lambda (e) (bytes-length (hash-ref e 'bytes))) helper-entries)))

  (define listed (for/or ([s (in-list (list-workspace-skills))])
                   (and (equal? (hash-ref s 'name) "helper") s)))
  (check-equal? (hash-ref listed 'files) 4)
  (check-true (hash-ref listed 'scripts))

  ;; The detail record lists every file with its size.
  (define detail (read-workspace-skill-record "helper"))
  (check-equal? (hash-ref detail 'name) "helper")
  (check-equal? (hash-ref detail 'description) "A helper skill")
  (define detail-paths (map (lambda (f) (hash-ref f 'path)) (hash-ref detail 'files)))
  (check-equal? detail-paths '("SKILL.md" "assets/logo.bin" "references/notes.md" "scripts/run.rkt"))

  ;; The dispatch reader returns text files as UTF-8 content and binary files
  ;; as base64 with the binary flag, sorted by path.
  (define files (read-workspace-skill-files "helper"))
  (define by-path (for/hash ([f (in-list files)]) (values (hash-ref f 'path) f)))
  (check-equal? (hash-ref (hash-ref by-path "SKILL.md") 'content)
                (bytes->string/utf-8 helper-md))
  (check-equal? (hash-ref (hash-ref by-path "scripts/run.rkt") 'content) "#lang racket/base\n")
  (define logo (hash-ref by-path "assets/logo.bin"))
  (check-true (hash-ref logo 'binary #f))
  (check-equal? (base64-decode (string->bytes/utf-8 (hash-ref logo 'base64))) #"\xff\xfe\0binary")

  ;; Renaming moves the whole directory and keeps every file.
  (define renamed (rename-workspace-skill! "helper" "helper-two"))
  (check-equal? (hash-ref renamed 'name) "helper-two")
  (check-false (read-workspace-skill "helper"))
  (check-equal? (length (hash-ref (read-workspace-skill-record "helper-two") 'files))
                (length helper-entries))

  ;; Rewriting SKILL.md keeps the supporting files in place.
  (define edited-md "---\nname: helper-two\ndescription: Updated\n---\n# Helper\n")
  (define edited (update-workspace-skill-markdown! "helper-two" edited-md))
  (check-equal? (hash-ref edited 'description) "Updated")
  (check-equal? (hash-ref edited 'files) 4)

  ;; A front matter name that disagrees with the directory is refused.
  (check-equal?
   (skill-code (lambda () (update-workspace-skill-markdown!
                           "helper-two" "---\nname: other\n---\n# x\n")))
   'bad-skill-name)

  ;; A skill without a SKILL.md at its root is refused.
  (check-equal?
   (skill-code (lambda ()
                 (create-workspace-skill-entries! "nodoc"
                                                   (list (entry "notes.md" #"hi")))))
   'invalid-skill-payload)

  ;; Paths that escape the skill directory are refused.
  (for ([bad '("../escape.md" "a/../../escape.md" "/absolute.md" "C:/drive.md" "a/../b.md")])
    (check-equal?
     (skill-code (lambda ()
                    (create-workspace-skill-entries!
                     "badpath"
                     (list (entry "SKILL.md" helper-md) (entry bad #"x")))))
     'invalid-skill-payload))

  ;; A single file over the 1 MB limit is refused.
  (check-equal?
   (skill-code (lambda ()
                 (create-workspace-skill-entries!
                  "bigfile"
                  (list (entry "SKILL.md" helper-md)
                        (entry "big.bin" (make-bytes 1048577 65))))))
   'too-large)

  ;; More than 200 files is refused.
  (define many-files
    (cons (entry "SKILL.md" helper-md)
          (for/list ([i (in-range 200)])
            (entry (format "refs/~a.md" i) #"x"))))
  (check-equal?
   (skill-code (lambda () (create-workspace-skill-entries! "many" many-files)))
   'too-many-files)

  ;; A skill over the 8 MB total is refused, even when every file fits the
  ;; per-file limit.
  (define fat-files
    (cons (entry "SKILL.md" helper-md)
          (for/list ([i (in-range 9)])
            (entry (format "refs/~a.bin" i) (make-bytes 1000000 65)))))
  (check-equal?
   (skill-code (lambda () (create-workspace-skill-entries! "fat" fat-files)))
   'too-large)

  ;; Without an explicit name the common top folder names the skill, and the
  ;; folder prefix is stripped from every entry. AppleDouble and __MACOSX
  ;; noise is dropped.
  (define packed
    (list (entry "tlai-demo/SKILL.md" helper-md)
          (entry "tlai-demo/scripts/demo.rkt" (string->bytes/utf-8 "#lang racket/base\n"))
          (entry "tlai-demo/._SKILL.md" #"x")
          (entry "__MACOSX/tlai-demo/._SKILL.md" #"x")))
  (define unpacked (create-workspace-skill-entries! "" packed))
  (check-equal? (hash-ref unpacked 'name) "tlai-demo")
  (check-equal? (hash-ref unpacked 'files) 2)
  (define demo-detail (read-workspace-skill-record "tlai-demo"))
  (check-equal? (map (lambda (f) (hash-ref f 'path)) (hash-ref demo-detail 'files))
                '("SKILL.md" "scripts/demo.rkt"))

  ;; Runtime: the declared front matter wins; absent, the scripts/ file
  ;; suffixes infer racket/python/node in the fixed order.
  (check-equal? (read-workspace-skill-runtime "helper-two") '("racket"))

  (create-workspace-skill! "pyonly" "---\nruntime: python\n---\n# Py\n")
  (check-equal? (read-workspace-skill-runtime "pyonly") '("python"))

  (create-workspace-skill-entries! "mixed"
    (list (entry "SKILL.md" (string->bytes/utf-8 "---\nruntime: [racket, node]\n---\n# Mixed\n"))
          (entry "scripts/a.py" #"print(1)\n")))
  (check-equal? (read-workspace-skill-runtime "mixed") '("racket" "node"))

  (create-workspace-skill-entries! "poly"
    (list (entry "SKILL.md" helper-md)
          (entry "scripts/x.rkt" #"#lang racket/base\n")
          (entry "scripts/y.py" #"print(1)\n")
          (entry "scripts/z.mjs" #"export {}\n")))
  (check-equal? (read-workspace-skill-runtime "poly") '("racket" "python" "node"))

  (check-equal? (read-workspace-skill-runtime "ghost") '()))

(delete-directory/files root2)
