#lang racket/base

;; The workspace skills library: one directory per skill beside the agents
;; directory, holding a SKILL.md in the agentskills.io shape plus arbitrary
;; supporting files (scripts/, references/, assets/). The library is shared
;; by every agent in the workspace; an agent's enabled skills are a list of
;; names stored on the agent record. The per-agent agents/<id>/skills/
;; directory (memory.rkt) stays for skills the agent writes for itself.
;;
;;   workspaces/<ws>/skills/<name>/SKILL.md
;;                                  scripts/ references/ assets/ ...
;;
;; A SKILL.md begins with a front matter block naming `name` and
;; `description`; the skill's name is its directory. The markdown body is
;; what an engine is told to read before a task the skill covers.

(provide current-skills-dir
         workspace-skills-dir
         valid-skill-name?
         list-workspace-skills
         read-workspace-skill
         read-workspace-skill-record
         read-workspace-skill-files
         read-workspace-skill-runtime
         read-workspace-skill-dispatch
         create-workspace-skill!
         create-workspace-skill-entries!
         rename-workspace-skill!
         update-workspace-skill-markdown!
         delete-workspace-skill!
         exn:fail:skill
         exn:fail:skill?
         exn:fail:skill-code)

(require crypto
         (only-in crypto/libcrypto libcrypto-factory)
         racket/file
         racket/list
         racket/match
         racket/path
         racket/set
         racket/string
         net/base64)

;; The digest factory is pinned to libcrypto (as the updater does): the
;; default factory loads gmp, which is not on every host.
(crypto-factories (list libcrypto-factory))

(define skill-file "SKILL.md")

;; Upload guards: one file, one skill, and the entry count a skill may carry.
(define max-file-bytes (* 1024 1024))
(define max-skill-bytes (* 8 1024 1024))
(define max-skill-files 200)

;; Where the library lives; a parameter so tests point it at a temp dir,
;; the same way current-agents-dir is bound per account and workspace.
(define current-skills-dir
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "skills")))

(define (workspace-skills-dir) (current-skills-dir))

;; Skill ids are lowercase letters, digits and dashes, starting with a
;; letter or digit, up to 64 characters.
(define (valid-skill-name? name)
  (and (string? name)
       (<= 1 (string-length name) 64)
       (regexp-match? #rx"^[a-z0-9][a-z0-9-]*$" name)))

;; Raised for a library refusal: `code` is one of `bad-skill-name`,
;; `skill-exists`, `no-such-skill`, `invalid-skill-payload`, `too-large`,
;; `too-many-files`, the same error-condition style the operation table maps
;; to a 400, 404 or 409.
(struct exn:fail:skill exn:fail (code) #:transparent)

(define (skill-error code message)
  (raise (exn:fail:skill message (current-continuation-marks) code)))

;; A plain id is followed into the library; anything with a separator
;; could reach outside the skills directory.
(define (skill-dir name)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (build-path (workspace-skills-dir) name))

;; ---------- front matter ---------------------------------------------------------

;; One `key:` value from the front matter block, or #f when the file has no
;; front matter or no such key.
(define (front-matter-field text key)
  (define lines (string-split text "\n"))
  (define prefix (string-append key ":"))
  (if (not (and (pair? lines) (string=? (string-trim (car lines)) "---")))
      #f
      (let loop ([rest (cdr lines)])
        (match rest
          ['() #f]
          [(cons line _) #:when (string=? (string-trim line) "---") #f]
          [(cons line more)
           (define trimmed (string-trim line))
           (if (string-prefix? trimmed prefix)
               (string-trim (string-trim (substring trimmed (string-length prefix))) #px"[\"']")
               (loop more))]))))

(define (front-matter-description text) (front-matter-field text "description"))
(define (front-matter-name text) (front-matter-field text "name"))

;; The `runtime:` front matter value: one runtime (`racket`) or a list
;; (`[racket, python]`). Returns a list of trimmed strings, #f when the
;; field is absent.
(define (front-matter-runtime text)
  (define raw (front-matter-field text "runtime"))
  (and raw
       (let ([cleaned (string-trim (string-trim raw) #px"[\\[\\]]")])
         (filter non-empty-string?
                 (for/list ([piece (in-list (string-split cleaned ","))])
                   (string-trim (string-trim piece) #px"[\"']"))))))

;; The runtime a script file calls for, inferred from its path under
;; scripts/: .rkt -> racket, .py -> python, .js/.mjs -> node.
(define (file-runtime path)
  (cond [(string-suffix? path ".rkt") 'racket]
        [(string-suffix? path ".py") 'python]
        [(or (string-suffix? path ".js") (string-suffix? path ".mjs")) 'node]
        [else #f]))

(define (infer-runtime files)
  (define found
    (for/set ([f (in-list files)]
              #:when (string-prefix? (hash-ref f 'path "") "scripts/"))
      (file-runtime (hash-ref f 'path ""))))
  (map symbol->string (filter (lambda (r) (set-member? found r))
                              '(racket python node))))

;; The runtimes this skill needs: the declared front matter list when
;; present, otherwise inferred from the scripts/ files in the skill
;; directory. An unknown skill or unreadable library yields no runtimes.
(define (read-workspace-skill-runtime name)
  (with-handlers ([exn:fail? (lambda (_) '())])
    (define md (read-workspace-skill name))
    (define declared (and md (front-matter-runtime md)))
    (cond
      [(not md) '()]
      [(pair? declared) declared]
      [else (infer-runtime (read-workspace-skill-files name))])))

;; ---------- entry paths ------------------------------------------------------------

;; A relative entry path inside a skill directory: `/`-separated, no drive,
;; no leading slash, no `.` or `..` segment, no colon. Returns the normalized
;; path string, or #f when it escapes the skill directory.
(define (safe-relative-path raw)
  (define s (string-trim (or (and (string? raw) raw) "")))
  (cond
    [(string=? s "") #f]
    [(string-prefix? s "/") #f]
    [(regexp-match? #rx"^[A-Za-z]:" s) #f]
    [else
     (define parts (string-split (string-replace s "\\" "/") "/"))
     (and (for/and ([seg (in-list parts)])
            (not (or (string=? seg "") (string=? seg ".") (string=? seg "..")
                     (string-contains? seg ":"))))
          (string-join parts "/"))]))

;; macOS Archive Utility drops AppleDouble `._*` files and a `__MACOSX/`
;; folder into every zip; neither belongs in a skill.
(define (zip-skip-path? path)
  (or (string-prefix? path "__MACOSX/")
      (string-prefix? (path->string (file-name-from-path path)) "._")))

;; ---------- on-disk listing --------------------------------------------------------

;; Every regular file under `dir`, as (cons relative-path size), sorted by
;; path. Symlinks are skipped so a skill cannot point outside its directory.
(define (walk-skill-dir dir)
  (define (walk path rel)
    (cond
      [(link-exists? path) '()]
      [(directory-exists? path)
       (append-map (lambda (e)
                     (walk (build-path path e) (append rel (list (path->string e)))))
                   (directory-list path))]
      [(file-exists? path)
       (list (cons (string-join rel "/") (bytes-length (file->bytes path))))]
      [else '()]))
  (sort (walk dir '()) string<? #:key car))

(define (skill-has-scripts? files)
  (for/or ([p (in-list files)])
    (string-prefix? (car p) "scripts/")))

(define (skill-record name markdown files)
  (hasheq 'name name
          'description (or (front-matter-description markdown) "")
          'markdown markdown
          'files (length files)
          'scripts (skill-has-scripts? files)
          'bytes (apply + (map cdr files))))

;; The record for one library entry, or #f when the directory has no
;; SKILL.md.
(define (entry-record dir entry)
  (define name (path->string entry))
  (define base (build-path dir entry))
  (define file (build-path base skill-file))
  (and (directory-exists? base)
       (file-exists? file)
       (skill-record name (file->string file) (walk-skill-dir base))))

;; Every skill in the library: one record per directory that holds a
;; SKILL.md, with its name, description, markdown body, file count, whether
;; it carries a scripts/ folder, and total bytes.
(define (list-workspace-skills)
  (define dir (workspace-skills-dir))
  (if (not (directory-exists? dir))
      '()
      (filter values
              (for/list ([entry (in-list (directory-list dir))])
                (entry-record dir entry)))))

;; The markdown body of one skill, or #f when the name is unknown.
(define (read-workspace-skill name)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define dir (skill-dir name))
    (define file (build-path dir skill-file))
    (and (file-exists? file) (file->string file))))

;; One skill's full record for the detail view: name, description, markdown
;; and every file with its size. #f when the name is unknown.
(define (read-workspace-skill-record name)
  (define dir (skill-dir name))
  (define file (build-path dir skill-file))
  (and (file-exists? file)
       (let* ([files (walk-skill-dir dir)]
              [markdown (file->string file)]
              [detail-files (map (lambda (p) (hasheq 'path (car p) 'bytes (cdr p))) files)])
         (hasheq 'name name
                 'description (or (front-matter-description markdown) "")
                 'markdown markdown
                 'files detail-files))))

;; A byte string is text when it carries no NUL byte and decodes strict
;; UTF-8; otherwise it is treated as binary.
(define (text-bytes? b)
  (and (not (for/or ([byte (in-bytes b)]) (zero? byte)))
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (bytes->string/utf-8 b #f) #t)))

;; One dispatch entry for a file under the skill directory.
(define (skill-entry-value dir path)
  (define b (file->bytes (apply build-path dir (string-split path "/"))))
  (if (text-bytes? b)
      (hasheq 'path path 'content (bytes->string/utf-8 b))
      (hasheq 'path path 'binary #t
              'base64 (bytes->string/utf-8 (base64-encode b #"")))))

;; The skill's files for dispatch, sorted by path. Text files arrive as a
;; UTF-8 `content` string; binary files arrive as base64 under `base64` with
;; `binary` set. #f when the name is unknown.
(define (read-workspace-skill-files name)
  (with-handlers ([exn:fail:skill? (lambda (e) (raise e))]
                  [exn:fail? (lambda (_) #f)])
    (define dir (skill-dir name))
    (define file (build-path dir skill-file))
    (and (file-exists? file)
         (let ([entries (for/list ([p (in-list (walk-skill-dir dir))])
                          (skill-entry-value dir (car p)))])
           (sort entries (lambda (a b)
                           (string<? (hash-ref a 'path) (hash-ref b 'path))))))))

;; SHA-256 hex digest over the sorted (path, file bytes) pairs, so a skill
;; that did not change gets the same hash across turns and the node can keep
;; its cached copy instead of receiving the files again.
(define (skill-files-hash dir)
  (define out (open-output-bytes))
  (for ([p (in-list (walk-skill-dir dir))])
    (display (string->bytes/utf-8 (car p)) out)
    (display #"\0" out)
    (display (file->bytes (apply build-path dir (string-split (car p) "/"))) out)
    (display #"\0" out))
  (bytes->hex-string (digest 'sha256 (get-output-bytes out))))

;; The dispatch record the hub puts on a job: name, content hash and the
;; whole file list. The node caches one directory per `<name>-<hash>` and
;; asks the hub to omit files it already holds. #f when the name is unknown.
(define (read-workspace-skill-dispatch name)
  (with-handlers ([exn:fail:skill? (lambda (e) (raise e))]
                  [exn:fail? (lambda (_) #f)])
    (define dir (skill-dir name))
    (define file (build-path dir skill-file))
    (and (file-exists? file)
         (hasheq 'name name
                 'hash (skill-files-hash dir)
                 'files (read-workspace-skill-files name)))))

;; ---------- creation ---------------------------------------------------------------

;; Writes a new skill: the name must be valid and unused, the markdown
;; stored under its directory as SKILL.md. Returns the skill record.
(define (create-workspace-skill! name markdown)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (define dir (skill-dir name))
  (when (directory-exists? dir)
    (skill-error 'skill-exists (format "skill ~a already exists" name)))
  (make-directory* dir)
  (display-to-file markdown (build-path dir skill-file) #:exists 'replace)
  (skill-record name markdown (walk-skill-dir dir)))

;; Normalize incoming entries: (list (hash 'path string 'bytes bytes)),
;; dropping AppleDouble and __MACOSX noise and refusing unsafe paths.
(define (clean-entries entries)
  (filter values
          (for/list ([e (in-list entries)])
            (define path (hash-ref e 'path ""))
            (define bytes (hash-ref e 'bytes #""))
            (define cleaned (safe-relative-path path))
            (unless cleaned
              (skill-error 'invalid-skill-payload (format "unsafe entry path ~a" path)))
            (unless (bytes? bytes)
              (skill-error 'invalid-skill-payload (format "entry ~a is not bytes" cleaned)))
            (and (not (zip-skip-path? cleaned))
                 (hash 'path cleaned 'bytes bytes)))))

;; The single common top folder of the entries, when every entry sits under
;; one; otherwise #f (a SKILL.md at the root has no top folder).
(define (common-top-folder entries)
  (define roots
    (for/list ([e (in-list entries)])
      (define parts (string-split (hash-ref e 'path) "/"))
      (if (= (length parts) 1) #f (car parts))))
  (and (pair? roots)
       (andmap string? roots)
       (= (length (remove-duplicates roots)) 1)
       (car roots)))

;; Remove the common top folder from every entry path.
(define (strip-folder entries folder)
  (define prefix (string-append folder "/"))
  (for/list ([e (in-list entries)])
    (hash 'path (substring (hash-ref e 'path) (string-length prefix))
          'bytes (hash-ref e 'bytes))))

;; Resolve the skill name when the upload did not give one: the archive's
;; top folder first, then the SKILL.md front matter `name`.
(define (derive-skill-name entries folder)
  (define md-entry (for/or ([e (in-list entries)])
                     (and (equal? (hash-ref e 'path) skill-file) e)))
  (or folder
      (and md-entry (front-matter-name (bytes->string/utf-8 (hash-ref md-entry 'bytes #""))))))

;; Check the upload against the per-file, per-skill and count guards.
(define (check-entry-limits entries)
  (when (> (length entries) max-skill-files)
    (skill-error 'too-many-files
                 (format "skill carries ~a files; the limit is ~a"
                         (length entries) max-skill-files)))
  (for ([e (in-list entries)])
    (define bytes (hash-ref e 'bytes))
    (when (> (bytes-length bytes) max-file-bytes)
      (skill-error 'too-large (format "file ~a is over the 1 MB limit" (hash-ref e 'path)))))
  (define total (apply + (map (lambda (e) (bytes-length (hash-ref e 'bytes))) entries)))
  (when (> total max-skill-bytes)
    (skill-error 'too-large (format "skill is ~a bytes; the 8 MB limit applies" total))))

;; Writes a new skill from a list of entries. `name` may be #f or "" to
;; derive it from the archive folder or SKILL.md front matter. Each entry is
;; a hash with `path` and `bytes`. Returns the skill record.
(define (create-workspace-skill-entries! name entries)
  (define cleaned0 (clean-entries entries))
  (when (null? cleaned0)
    (skill-error 'invalid-skill-payload "no skill files to store"))
  (define folder (common-top-folder cleaned0))
  (define cleaned (if folder (strip-folder cleaned0 folder) cleaned0))
  (unless (member skill-file (map (lambda (e) (hash-ref e 'path)) cleaned))
    (skill-error 'invalid-skill-payload "a SKILL.md is required at the skill root"))
  (define skill-name
    (or (and (non-empty-string? name) name) (derive-skill-name cleaned folder)))
  (unless (valid-skill-name? skill-name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" skill-name)))
  (check-entry-limits cleaned)
  (define dir (skill-dir skill-name))
  (when (directory-exists? dir)
    (skill-error 'skill-exists (format "skill ~a already exists" skill-name)))
  (make-directory* dir)
  (for ([e (in-list cleaned)])
    (define rel (string-split (hash-ref e 'path) "/"))
    (define target (apply build-path dir rel))
    (make-directory* (path-only target))
    (display-to-file (hash-ref e 'bytes) target #:exists 'replace))
  (skill-record skill-name (file->string (build-path dir skill-file))
                 (walk-skill-dir dir)))

;; Renames a skill: the old name must exist, the new name must be valid and
;; unused.
(define (rename-workspace-skill! old new)
  (unless (valid-skill-name? old)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" old)))
  (unless (valid-skill-name? new)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" new)))
  (define src (skill-dir old))
  (if (not (directory-exists? src))
      (skill-error 'no-such-skill (format "no such skill ~a" old))
      (let ([dst (build-path (workspace-skills-dir) new)])
        (when (directory-exists? dst)
          (skill-error 'skill-exists (format "skill ~a already exists" new)))
        (rename-file-or-directory src dst)
        (skill-record new (file->string (build-path dst skill-file))
                       (walk-skill-dir dst)))))

;; Rewrites only the SKILL.md of an existing skill; every other file stays
;; in place. A front matter `name:` that disagrees with the directory name
;; is refused, since the directory is the skill's identity.
(define (update-workspace-skill-markdown! name markdown)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (define dir (skill-dir name))
  (if (not (directory-exists? dir))
      (skill-error 'no-such-skill (format "no such skill ~a" name))
      (let ([fm-name (front-matter-name markdown)])
        (when (and fm-name (not (equal? fm-name name)))
          (skill-error 'bad-skill-name
                       (format "front matter name ~a does not match directory ~a" fm-name name)))
        (display-to-file markdown (build-path dir skill-file) #:exists 'replace)
        (skill-record name markdown (walk-skill-dir dir)))))

;; Removes a skill from the library. An unknown name is a no-such-skill
;; error.
(define (delete-workspace-skill! name)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (define dir (skill-dir name))
  (if (not (directory-exists? dir))
      (skill-error 'no-such-skill (format "no such skill ~a" name))
      (delete-directory/files dir)))
