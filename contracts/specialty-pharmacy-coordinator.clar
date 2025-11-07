;; Specialty Pharmacy Distribution Platform
;; Manages specialty medications with prior authorizations, patient assistance, cold chain delivery, and adherence monitoring

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-not-eligible (err u105))
(define-constant err-temp-violation (err u106))
(define-constant err-already-approved (err u107))

;; Data Variables
(define-data-var prescription-nonce uint u0)
(define-data-var auth-nonce uint u0)
(define-data-var assistance-nonce uint u0)
(define-data-var delivery-nonce uint u0)
(define-data-var adherence-nonce uint u0)

;; Status constants
(define-constant status-pending "pending")
(define-constant status-approved "approved")
(define-constant status-denied "denied")
(define-constant status-active "active")
(define-constant status-completed "completed")
(define-constant status-cancelled "cancelled")

;; Data Maps

;; Prescription records
(define-map prescriptions
    { prescription-id: uint }
    {
        patient: principal,
        prescriber: principal,
        medication-name: (string-utf8 256),
        quantity: uint,
        diagnosis: (string-utf8 256),
        created-at: uint,
        requires-prior-auth: bool,
        prior-auth-id: (optional uint),
        status: (string-ascii 20)
    }
)

;; Prior authorization records
(define-map prior-authorizations
    { auth-id: uint }
    {
        prescription-id: uint,
        submitter: principal,
        medical-justification: (string-utf8 1024),
        supporting-docs: (string-utf8 256),
        submitted-at: uint,
        reviewed-at: (optional uint),
        reviewer: (optional principal),
        status: (string-ascii 20),
        denial-reason: (optional (string-utf8 512))
    }
)

;; Patient assistance programs
(define-map patient-assistance
    { assistance-id: uint }
    {
        prescription-id: uint,
        patient: principal,
        household-income: uint,
        household-size: uint,
        program-type: (string-ascii 50),
        enrolled-at: uint,
        approved: bool,
        approval-date: (optional uint),
        coverage-amount: uint
    }
)

;; Cold chain deliveries
(define-map deliveries
    { delivery-id: uint }
    {
        prescription-id: uint,
        carrier: principal,
        shipped-at: uint,
        delivered-at: (optional uint),
        temp-min: int,
        temp-max: int,
        temp-violations: uint,
        tracking-url: (string-utf8 256),
        status: (string-ascii 30)
    }
)

;; Adherence monitoring
(define-map adherence-records
    { adherence-id: uint }
    {
        prescription-id: uint,
        patient: principal,
        doses-taken: uint,
        doses-missed: uint,
        last-dose-date: uint,
        adherence-rate: uint,
        intervention-required: bool
    }
)

;; Authorization maps
(define-map prescribers principal bool)
(define-map pharmacists principal bool)
(define-map insurance-coordinators principal bool)
(define-map delivery-personnel principal bool)

;; Authorization functions
(define-public (add-prescriber (prescriber principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set prescribers prescriber true))
    )
)

(define-public (add-pharmacist (pharmacist principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set pharmacists pharmacist true))
    )
)

(define-public (add-insurance-coordinator (coordinator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set insurance-coordinators coordinator true))
    )
)

(define-public (add-delivery-personnel (personnel principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set delivery-personnel personnel true))
    )
)

;; Helper functions
(define-private (is-prescriber (prescriber principal))
    (default-to false (map-get? prescribers prescriber))
)

(define-private (is-pharmacist (pharmacist principal))
    (default-to false (map-get? pharmacists pharmacist))
)

(define-private (is-insurance-coordinator (coordinator principal))
    (default-to false (map-get? insurance-coordinators coordinator))
)

(define-private (is-delivery-personnel (personnel principal))
    (default-to false (map-get? delivery-personnel personnel))
)

;; Core prescription functions
(define-public (create-prescription
    (patient principal)
    (medication-name (string-utf8 256))
    (quantity uint)
    (diagnosis (string-utf8 256))
    (requires-prior-auth bool))
    (let
        (
            (prescription-id (+ (var-get prescription-nonce) u1))
        )
        (asserts! (or (is-prescriber tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (> quantity u0) err-not-eligible)
        
        (map-set prescriptions
            { prescription-id: prescription-id }
            {
                patient: patient,
                prescriber: tx-sender,
                medication-name: medication-name,
                quantity: quantity,
                diagnosis: diagnosis,
                created-at: stacks-block-height,
                requires-prior-auth: requires-prior-auth,
                prior-auth-id: none,
                status: (if requires-prior-auth status-pending status-active)
            }
        )
        
        (var-set prescription-nonce prescription-id)
        (ok prescription-id)
    )
)

;; Prior authorization workflow
(define-public (submit-prior-auth
    (prescription-id uint)
    (medical-justification (string-utf8 1024))
    (supporting-docs (string-utf8 256)))
    (let
        (
            (prescription (unwrap! (map-get? prescriptions { prescription-id: prescription-id }) err-not-found))
            (auth-id (+ (var-get auth-nonce) u1))
        )
        (asserts! (or (is-prescriber tx-sender) (is-pharmacist tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (get requires-prior-auth prescription) err-invalid-status)
        (asserts! (is-none (get prior-auth-id prescription)) err-already-exists)
        
        (map-set prior-authorizations
            { auth-id: auth-id }
            {
                prescription-id: prescription-id,
                submitter: tx-sender,
                medical-justification: medical-justification,
                supporting-docs: supporting-docs,
                submitted-at: stacks-block-height,
                reviewed-at: none,
                reviewer: none,
                status: status-pending,
                denial-reason: none
            }
        )
        
        (map-set prescriptions
            { prescription-id: prescription-id }
            (merge prescription { prior-auth-id: (some auth-id) })
        )
        
        (var-set auth-nonce auth-id)
        (ok auth-id)
    )
)

;; Review prior authorization
(define-public (review-prior-auth
    (auth-id uint)
    (approved bool)
    (denial-reason (optional (string-utf8 512))))
    (let
        (
            (auth (unwrap! (map-get? prior-authorizations { auth-id: auth-id }) err-not-found))
            (prescription (unwrap! (map-get? prescriptions { prescription-id: (get prescription-id auth) }) err-not-found))
        )
        (asserts! (or (is-insurance-coordinator tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (is-eq (get status auth) status-pending) err-invalid-status)
        
        (map-set prior-authorizations
            { auth-id: auth-id }
            (merge auth {
                reviewed-at: (some stacks-block-height),
                reviewer: (some tx-sender),
                status: (if approved status-approved status-denied),
                denial-reason: denial-reason
            })
        )
        
        (map-set prescriptions
            { prescription-id: (get prescription-id auth) }
            (merge prescription {
                status: (if approved status-active status-denied)
            })
        )
        
        (ok true)
    )
)

;; Patient assistance enrollment
(define-public (enroll-patient-assistance
    (prescription-id uint)
    (household-income uint)
    (household-size uint)
    (program-type (string-ascii 50)))
    (let
        (
            (prescription (unwrap! (map-get? prescriptions { prescription-id: prescription-id }) err-not-found))
            (assistance-id (+ (var-get assistance-nonce) u1))
            (income-threshold u75000)
            (eligible (< household-income (* income-threshold household-size)))
        )
        (asserts! (or (is-eq tx-sender (get patient prescription)) (is-pharmacist tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        
        (map-set patient-assistance
            { assistance-id: assistance-id }
            {
                prescription-id: prescription-id,
                patient: (get patient prescription),
                household-income: household-income,
                household-size: household-size,
                program-type: program-type,
                enrolled-at: stacks-block-height,
                approved: eligible,
                approval-date: (if eligible (some stacks-block-height) none),
                coverage-amount: (if eligible u10000 u0)
            }
        )
        
        (var-set assistance-nonce assistance-id)
        (ok assistance-id)
    )
)

;; Create cold chain delivery
(define-public (create-delivery
    (prescription-id uint)
    (temp-min int)
    (temp-max int)
    (tracking-url (string-utf8 256)))
    (let
        (
            (prescription (unwrap! (map-get? prescriptions { prescription-id: prescription-id }) err-not-found))
            (delivery-id (+ (var-get delivery-nonce) u1))
        )
        (asserts! (or (is-pharmacist tx-sender) (is-delivery-personnel tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (is-eq (get status prescription) status-active) err-invalid-status)
        
        (map-set deliveries
            { delivery-id: delivery-id }
            {
                prescription-id: prescription-id,
                carrier: tx-sender,
                shipped-at: stacks-block-height,
                delivered-at: none,
                temp-min: temp-min,
                temp-max: temp-max,
                temp-violations: u0,
                tracking-url: tracking-url,
                status: "in-transit"
            }
        )
        
        (var-set delivery-nonce delivery-id)
        (ok delivery-id)
    )
)

;; Complete delivery
(define-public (complete-delivery
    (delivery-id uint)
    (final-temp-min int)
    (final-temp-max int))
    (let
        (
            (delivery (unwrap! (map-get? deliveries { delivery-id: delivery-id }) err-not-found))
            (temp-violation (or (< final-temp-min (get temp-min delivery)) (> final-temp-max (get temp-max delivery))))
        )
        (asserts! (or (is-delivery-personnel tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (is-none (get delivered-at delivery)) err-already-approved)
        
        (map-set deliveries
            { delivery-id: delivery-id }
            (merge delivery {
                delivered-at: (some stacks-block-height),
                temp-violations: (if temp-violation (+ (get temp-violations delivery) u1) (get temp-violations delivery)),
                status: (if temp-violation "completed-with-violations" status-completed)
            })
        )
        
        (ok true)
    )
)

;; Record adherence
(define-public (record-adherence
    (prescription-id uint)
    (doses-taken uint)
    (doses-missed uint)
    (last-dose-date uint))
    (let
        (
            (prescription (unwrap! (map-get? prescriptions { prescription-id: prescription-id }) err-not-found))
            (adherence-id (+ (var-get adherence-nonce) u1))
            (total-doses (+ doses-taken doses-missed))
            (adherence-rate (if (> total-doses u0) (/ (* doses-taken u100) total-doses) u0))
            (intervention-needed (< adherence-rate u80))
        )
        (asserts! (or (is-eq tx-sender (get patient prescription)) (is-pharmacist tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        
        (map-set adherence-records
            { adherence-id: adherence-id }
            {
                prescription-id: prescription-id,
                patient: (get patient prescription),
                doses-taken: doses-taken,
                doses-missed: doses-missed,
                last-dose-date: last-dose-date,
                adherence-rate: adherence-rate,
                intervention-required: intervention-needed
            }
        )
        
        (var-set adherence-nonce adherence-id)
        (ok adherence-id)
    )
)

;; Read-only functions

(define-read-only (get-prescription (prescription-id uint))
    (ok (map-get? prescriptions { prescription-id: prescription-id }))
)

(define-read-only (get-prior-auth (auth-id uint))
    (ok (map-get? prior-authorizations { auth-id: auth-id }))
)

(define-read-only (get-patient-assistance (assistance-id uint))
    (ok (map-get? patient-assistance { assistance-id: assistance-id }))
)

(define-read-only (get-delivery (delivery-id uint))
    (ok (map-get? deliveries { delivery-id: delivery-id }))
)

(define-read-only (get-adherence (adherence-id uint))
    (ok (map-get? adherence-records { adherence-id: adherence-id }))
)

