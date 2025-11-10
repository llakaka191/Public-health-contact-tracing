;; Contact Tracing Coordinator
;; Disease surveillance platform for identifying exposure contacts, coordinating testing,
;; monitoring quarantine compliance, and tracking disease transmission outcomes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-invalid-date (err u105))
(define-constant err-quarantine-active (err u106))

;; Status constants
(define-constant status-exposed u1)
(define-constant status-tested u2)
(define-constant status-positive u3)
(define-constant status-negative u4)
(define-constant status-quarantined u5)
(define-constant status-cleared u6)

;; Exposure level constants
(define-constant exposure-high u3)
(define-constant exposure-medium u2)
(define-constant exposure-low u1)

;; Data Variables
(define-data-var contact-nonce uint u0)
(define-data-var test-nonce uint u0)
(define-data-var quarantine-nonce uint u0)
(define-data-var guidance-nonce uint u0)
(define-data-var transmission-nonce uint u0)

;; Data Maps
(define-map contacts
    { contact-id: uint }
    {
        identifier: (string-ascii 64),
        index-case: (optional uint),
        exposure-date: uint,
        exposure-level: uint,
        status: uint,
        registered-by: principal,
        registered-at: uint
    }
)

(define-map testing-events
    { test-id: uint }
    {
        contact-id: uint,
        test-type: (string-ascii 32),
        scheduled-date: uint,
        result: (optional bool),
        result-date: (optional uint),
        verified-by: (optional principal),
        notes: (string-ascii 256)
    }
)

(define-map quarantine-records
    { quarantine-id: uint }
    {
        contact-id: uint,
        start-date: uint,
        end-date: uint,
        status: (string-ascii 16),
        compliance-score: uint,
        last-checkin: uint,
        violations: uint
    }
)

(define-map health-guidance
    { guidance-id: uint }
    {
        contact-id: uint,
        message-type: (string-ascii 32),
        content-hash: (string-ascii 64),
        delivered-at: uint,
        acknowledged: bool,
        acknowledged-at: (optional uint)
    }
)

(define-map transmission-chains
    { transmission-id: uint }
    {
        source-contact: uint,
        target-contact: uint,
        transmission-date: uint,
        probability: uint,
        confirmed: bool,
        recorded-by: principal
    }
)

(define-map health-authorities { authority: principal } { authorized: bool })
(define-map contact-tests { contact-id: uint } { test-count: uint })
(define-map contact-guidances { contact-id: uint } { guidance-count: uint })

;; Authorization Functions
(define-public (add-health-authority (authority principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set health-authorities { authority: authority } { authorized: true }))
    )
)

(define-public (remove-health-authority (authority principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set health-authorities { authority: authority } { authorized: false }))
    )
)

(define-read-only (is-health-authority (authority principal))
    (default-to false (get authorized (map-get? health-authorities { authority: authority })))
)

;; Contact Management Functions
(define-public (register-contact 
    (identifier (string-ascii 64))
    (index-case (optional uint))
    (exposure-date uint)
    (exposure-level uint))
    (let
        (
            (contact-id (+ (var-get contact-nonce) u1))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        (asserts! (<= exposure-level exposure-high) err-invalid-status)
        (asserts! (<= exposure-date block-height) err-invalid-date)
        
        (map-set contacts
            { contact-id: contact-id }
            {
                identifier: identifier,
                index-case: index-case,
                exposure-date: exposure-date,
                exposure-level: exposure-level,
                status: status-exposed,
                registered-by: tx-sender,
                registered-at: block-height
            }
        )
        (var-set contact-nonce contact-id)
        (ok contact-id)
    )
)

(define-public (update-contact-status (contact-id uint) (new-status uint))
    (let
        (
            (contact (unwrap! (map-get? contacts { contact-id: contact-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        (asserts! (<= new-status status-cleared) err-invalid-status)
        
        (ok (map-set contacts
            { contact-id: contact-id }
            (merge contact { status: new-status })
        ))
    )
)

(define-read-only (get-contact-info (contact-id uint))
    (ok (map-get? contacts { contact-id: contact-id }))
)

;; Testing Operations
(define-public (schedule-test
    (contact-id uint)
    (test-type (string-ascii 32))
    (scheduled-date uint)
    (notes (string-ascii 256)))
    (let
        (
            (test-id (+ (var-get test-nonce) u1))
            (contact (unwrap! (map-get? contacts { contact-id: contact-id }) err-not-found))
            (current-count (default-to u0 (get test-count (map-get? contact-tests { contact-id: contact-id }))))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        (asserts! (>= scheduled-date block-height) err-invalid-date)
        
        (map-set testing-events
            { test-id: test-id }
            {
                contact-id: contact-id,
                test-type: test-type,
                scheduled-date: scheduled-date,
                result: none,
                result-date: none,
                verified-by: none,
                notes: notes
            }
        )
        (map-set contact-tests { contact-id: contact-id } { test-count: (+ current-count u1) })
        (var-set test-nonce test-id)
        (ok test-id)
    )
)

(define-public (record-test-result
    (test-id uint)
    (result bool))
    (let
        (
            (test (unwrap! (map-get? testing-events { test-id: test-id }) err-not-found))
            (contact-id (get contact-id test))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        
        (map-set testing-events
            { test-id: test-id }
            (merge test {
                result: (some result),
                result-date: (some block-height),
                verified-by: (some tx-sender)
            })
        )
        
        (if result
            (try! (update-contact-status contact-id status-positive))
            (try! (update-contact-status contact-id status-negative))
        )
        
        (ok true)
    )
)

(define-read-only (get-test-info (test-id uint))
    (ok (map-get? testing-events { test-id: test-id }))
)

(define-read-only (get-contact-test-count (contact-id uint))
    (ok (default-to u0 (get test-count (map-get? contact-tests { contact-id: contact-id }))))
)

;; Quarantine Management
(define-public (initiate-quarantine
    (contact-id uint)
    (duration-blocks uint))
    (let
        (
            (quarantine-id (+ (var-get quarantine-nonce) u1))
            (contact (unwrap! (map-get? contacts { contact-id: contact-id }) err-not-found))
            (end-date (+ block-height duration-blocks))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        
        (map-set quarantine-records
            { quarantine-id: quarantine-id }
            {
                contact-id: contact-id,
                start-date: block-height,
                end-date: end-date,
                status: "active",
                compliance-score: u100,
                last-checkin: block-height,
                violations: u0
            }
        )
        (try! (update-contact-status contact-id status-quarantined))
        (var-set quarantine-nonce quarantine-id)
        (ok quarantine-id)
    )
)

(define-public (record-quarantine-checkin
    (quarantine-id uint)
    (compliance-issue bool))
    (let
        (
            (record (unwrap! (map-get? quarantine-records { quarantine-id: quarantine-id }) err-not-found))
            (new-violations (if compliance-issue (+ (get violations record) u1) (get violations record)))
            (new-score (if compliance-issue (- (get compliance-score record) u10) (get compliance-score record)))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        (asserts! (is-eq (get status record) "active") err-invalid-status)
        
        (ok (map-set quarantine-records
            { quarantine-id: quarantine-id }
            (merge record {
                last-checkin: block-height,
                violations: new-violations,
                compliance-score: new-score
            })
        ))
    )
)

(define-public (end-quarantine (quarantine-id uint))
    (let
        (
            (record (unwrap! (map-get? quarantine-records { quarantine-id: quarantine-id }) err-not-found))
            (contact-id (get contact-id record))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        (asserts! (>= block-height (get end-date record)) err-quarantine-active)
        
        (map-set quarantine-records
            { quarantine-id: quarantine-id }
            (merge record { status: "completed" })
        )
        (try! (update-contact-status contact-id status-cleared))
        (ok true)
    )
)

(define-read-only (get-quarantine-info (quarantine-id uint))
    (ok (map-get? quarantine-records { quarantine-id: quarantine-id }))
)

(define-read-only (calculate-remaining-days (quarantine-id uint))
    (match (map-get? quarantine-records { quarantine-id: quarantine-id })
        record
            (if (>= block-height (get end-date record))
                (ok u0)
                (ok (- (get end-date record) block-height))
            )
        err-not-found
    )
)

;; Health Guidance Functions
(define-public (send-health-guidance
    (contact-id uint)
    (message-type (string-ascii 32))
    (content-hash (string-ascii 64)))
    (let
        (
            (guidance-id (+ (var-get guidance-nonce) u1))
            (contact (unwrap! (map-get? contacts { contact-id: contact-id }) err-not-found))
            (current-count (default-to u0 (get guidance-count (map-get? contact-guidances { contact-id: contact-id }))))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        
        (map-set health-guidance
            { guidance-id: guidance-id }
            {
                contact-id: contact-id,
                message-type: message-type,
                content-hash: content-hash,
                delivered-at: block-height,
                acknowledged: false,
                acknowledged-at: none
            }
        )
        (map-set contact-guidances { contact-id: contact-id } { guidance-count: (+ current-count u1) })
        (var-set guidance-nonce guidance-id)
        (ok guidance-id)
    )
)

(define-public (acknowledge-guidance (guidance-id uint))
    (let
        (
            (guidance (unwrap! (map-get? health-guidance { guidance-id: guidance-id }) err-not-found))
        )
        (ok (map-set health-guidance
            { guidance-id: guidance-id }
            (merge guidance {
                acknowledged: true,
                acknowledged-at: (some block-height)
            })
        ))
    )
)

(define-read-only (get-guidance-info (guidance-id uint))
    (ok (map-get? health-guidance { guidance-id: guidance-id }))
)

(define-read-only (get-contact-guidance-count (contact-id uint))
    (ok (default-to u0 (get guidance-count (map-get? contact-guidances { contact-id: contact-id }))))
)

;; Transmission Tracking
(define-public (record-transmission
    (source-contact uint)
    (target-contact uint)
    (transmission-date uint)
    (probability uint))
    (let
        (
            (transmission-id (+ (var-get transmission-nonce) u1))
            (source (unwrap! (map-get? contacts { contact-id: source-contact }) err-not-found))
            (target (unwrap! (map-get? contacts { contact-id: target-contact }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        (asserts! (<= probability u100) err-invalid-status)
        
        (map-set transmission-chains
            { transmission-id: transmission-id }
            {
                source-contact: source-contact,
                target-contact: target-contact,
                transmission-date: transmission-date,
                probability: probability,
                confirmed: false,
                recorded-by: tx-sender
            }
        )
        (var-set transmission-nonce transmission-id)
        (ok transmission-id)
    )
)

(define-public (confirm-transmission (transmission-id uint))
    (let
        (
            (transmission (unwrap! (map-get? transmission-chains { transmission-id: transmission-id }) err-not-found))
        )
        (asserts! (or (is-eq tx-sender contract-owner) (is-health-authority tx-sender)) err-unauthorized)
        
        (ok (map-set transmission-chains
            { transmission-id: transmission-id }
            (merge transmission { confirmed: true })
        ))
    )
)

(define-read-only (get-transmission-info (transmission-id uint))
    (ok (map-get? transmission-chains { transmission-id: transmission-id }))
)

;; Analytics and Reporting
(define-read-only (get-contact-count)
    (ok (var-get contact-nonce))
)

(define-read-only (get-test-count)
    (ok (var-get test-nonce))
)

(define-read-only (get-quarantine-count)
    (ok (var-get quarantine-nonce))
)

(define-read-only (get-transmission-count)
    (ok (var-get transmission-nonce))
)

(define-read-only (get-guidance-count)
    (ok (var-get guidance-nonce))
)

