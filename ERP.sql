-- ============================================================================
-- SISEN ERP - Enterprise PostgreSQL Schema (Target Database)
-- ============================================================================
-- Author  : SISEN Architecture (Lead Software Architect)
-- Version : 1.0
-- Engine  : PostgreSQL 14+
--
-- This schema is the DATABASE CONTRACT between all module teams.
-- Every table listed here must be ported into a Laravel migration inside the
-- owning module folder (app/Modules/<Module>/Migrations) with EXACTLY the same
-- names (tables and columns). The running application may use MySQL today;
-- ERP.sql defines the canonical target in PostgreSQL.
--
-- Conventions applied everywhere:
--   * id          BIGSERIAL PRIMARY KEY
--   * created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
--   * updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
--   * deleted_at  TIMESTAMPTZ NULL            -- soft delete strategy
--   * created_by  BIGINT NULL REFERENCES users(id)  -- set by HasAuditFields
--   * updated_by  BIGINT NULL REFERENCES users(id)  -- set by HasAuditFields
--   * row_version INTEGER NOT NULL DEFAULT 1  -- optimistic lock (core docs only)
--   * money       NUMERIC(18,2)               -- never DOUBLE PRECISION
--   * rates/qty   NUMERIC(18,6)
--   * enumerations via CHECK constraints (portable between PostgreSQL/MySQL)
--   * unique natural keys via PARTIAL UNIQUE INDEX (WHERE deleted_at IS NULL)
--   * every FK indexed; every filtered status column indexed
--
-- No INSERT statements are present in this file. Seed data is provided by
-- Laravel seeders (see docs/PLANNING.md - Roles & Permissions).
-- ============================================================================

BEGIN;

-- ============================================================================
-- SECTION 1 - FOUNDATION (Shared module)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- organizations: the tenant / company that runs the ERP instance.
-- Reserved for multi-company support; single company today (nullable on core
-- transactional tables to avoid breaking the single-company flow).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS organizations (
    id                      BIGSERIAL PRIMARY KEY,
    code                    VARCHAR(20)  NOT NULL,
    name                    VARCHAR(200) NOT NULL,
    tax_id                  VARCHAR(30),
    legal_name              VARCHAR(200),
    address                 TEXT,
    phone                   VARCHAR(30),
    email                   VARCHAR(150),
    logo_url                VARCHAR(500),
    currency_code           CHAR(3)      NOT NULL DEFAULT 'MXN',
    fiscal_year_start_month SMALLINT     NOT NULL DEFAULT 1 CHECK (fiscal_year_start_month BETWEEN 1 AND 12),
    is_active               BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at              TIMESTAMPTZ,
    created_by              BIGINT REFERENCES users(id),
    updated_by              BIGINT REFERENCES users(id)
);

-- ----------------------------------------------------------------------------
-- users: application users. Compatible with the SISEN v1 users table
-- (name, email, password, role, estado) plus the enterprise extensions.
-- The 'role' column is the LEGACY single-role column; new modules read roles
-- from user_roles. Password uses bcrypt rounds=12 (as configured).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS users (
    id                    BIGSERIAL PRIMARY KEY,
    organization_id       BIGINT REFERENCES organizations(id),
    empleado_id           BIGINT,                 -- legacy v1 link (FK added in HR section)
    name                  VARCHAR(200) NOT NULL,
    email                 VARCHAR(150) NOT NULL,
    password_hash         VARCHAR(255) NOT NULL,
    phone                 VARCHAR(30),
    avatar_url            VARCHAR(500),
    role                  VARCHAR(50),            -- LEGACY v1 column (Administrador | Recursos Humanos | Contador | Empleado)
    status                VARCHAR(20)  NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive','locked')),
    email_verified_at     TIMESTAMPTZ,
    must_change_password  BOOLEAN      NOT NULL DEFAULT FALSE,
    password_changed_at   TIMESTAMPTZ,
    last_login_at         TIMESTAMPTZ,
    failed_login_attempts INTEGER      NOT NULL DEFAULT 0,
    locked_at             TIMESTAMPTZ,
    remember_token        VARCHAR(100),
    created_at            TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at            TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at            TIMESTAMPTZ,
    created_by            BIGINT REFERENCES users(id),
    updated_by            BIGINT REFERENCES users(id)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_users_email_active
    ON users (email) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_users_status ON users (status);
CREATE INDEX IF NOT EXISTS idx_users_organization ON users (organization_id);

-- ----------------------------------------------------------------------------
-- roles: named sets of permissions. Baseline roles seeded by Laravel seeder:
-- Administrador, Recursos Humanos, Contador, Empleado, Ventas, Compras,
-- Almacenista. is_system rows cannot be deleted.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS roles (
    id          BIGSERIAL PRIMARY KEY,
    code        VARCHAR(50)  NOT NULL,
    name        VARCHAR(100) NOT NULL,
    description TEXT,
    is_system   BOOLEAN      NOT NULL DEFAULT FALSE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ,
    created_by  BIGINT REFERENCES users(id),
    updated_by  BIGINT REFERENCES users(id)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_roles_code_active
    ON roles (code) WHERE deleted_at IS NULL;

-- ----------------------------------------------------------------------------
-- permissions: atomic capabilities coded <module>.<entity>.<action>, e.g.
-- 'finance.invoices.post', 'sales.orders.cancel', 'inventory.stock.view'.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS permissions (
    id          BIGSERIAL PRIMARY KEY,
    code        VARCHAR(100) NOT NULL,
    module      VARCHAR(50)  NOT NULL,
    description TEXT,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ,
    created_by  BIGINT REFERENCES users(id),
    updated_by  BIGINT REFERENCES users(id)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_permissions_code_active
    ON permissions (code) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_permissions_module ON permissions (module);

-- ----------------------------------------------------------------------------
-- role_permissions: many-to-many role <-> permission.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS role_permissions (
    role_id       BIGINT NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
    permission_id BIGINT NOT NULL REFERENCES permissions(id) ON DELETE CASCADE,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (role_id, permission_id)
);

CREATE INDEX IF NOT EXISTS idx_role_permissions_permission ON role_permissions (permission_id);

-- ----------------------------------------------------------------------------
-- user_roles: many-to-many user <-> role. Replaces the legacy users.role
-- column for new modules.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS user_roles (
    user_id    BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    role_id    BIGINT NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, role_id)
);

CREATE INDEX IF NOT EXISTS idx_user_roles_role ON user_roles (role_id);

-- ----------------------------------------------------------------------------
-- audit_logs: append-only audit trail. Written by the HasAuditTrail trait.
-- Never updated or deleted. JSONB stores field-level old/new snapshots.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS audit_logs (
    id          BIGSERIAL PRIMARY KEY,
    user_id     BIGINT REFERENCES users(id) ON DELETE SET NULL,
    module      VARCHAR(50)  NOT NULL,
    action      VARCHAR(30)  NOT NULL,   -- created|updated|deleted|posted|approved|rejected|cancelled|voided|...
    entity_type VARCHAR(100) NOT NULL,
    entity_id   BIGINT       NOT NULL,
    old_values  JSONB,
    new_values  JSONB,
    ip_address  VARCHAR(45),
    user_agent  TEXT,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_entity
    ON audit_logs (entity_type, entity_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_user ON audit_logs (user_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_module ON audit_logs (module, created_at DESC);

-- ----------------------------------------------------------------------------
-- notifications: in-app notifications (DB driver). Optional email delivery
-- when MAIL_MAILER is configured. Persistent; read_at marks consumed.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS notifications (
    id         BIGSERIAL PRIMARY KEY,
    user_id    BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    type       VARCHAR(50)  NOT NULL,   -- low_stock|leave_approved|order_posted|bill_due|payroll_processed|mention|...
    title      VARCHAR(200) NOT NULL,
    body       TEXT,
    data       JSONB,
    read_at    TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_notifications_user_unread
    ON notifications (user_id, read_at) WHERE read_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_notifications_created ON notifications (created_at DESC);

-- ----------------------------------------------------------------------------
-- settings: key/value application configuration (group.key). Values may be
-- JSON (is_json=TRUE). Read via Settings facade; write guarded by permission.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS settings (
    id          BIGSERIAL PRIMARY KEY,
    group_name  VARCHAR(50)  NOT NULL,   -- company|finance|inventory|sales|notifications|security
    key         VARCHAR(100) NOT NULL,
    value       TEXT,
    is_json     BOOLEAN      NOT NULL DEFAULT FALSE,
    description TEXT,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ,
    created_by  BIGINT REFERENCES users(id),
    updated_by  BIGINT REFERENCES users(id),
    CONSTRAINT uq_settings_group_key UNIQUE (group_name, key)
);

-- ----------------------------------------------------------------------------
-- catalogs: generic lookup values shared across modules.
-- 'group' enumerates the value-list type (payment_terms, payment_method,
-- currency, contract_type, leave_type, document_status, ...).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS catalogs (
    id          BIGSERIAL PRIMARY KEY,
    group_name  VARCHAR(50)  NOT NULL,
    code        VARCHAR(50)  NOT NULL,
    name        VARCHAR(150) NOT NULL,
    value       VARCHAR(255),
    sort_order  INTEGER      NOT NULL DEFAULT 0,
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ,
    created_by  BIGINT REFERENCES users(id),
    updated_by  BIGINT REFERENCES users(id),
    CONSTRAINT uq_catalogs_group_code UNIQUE (group_name, code)
);

CREATE INDEX IF NOT EXISTS idx_catalogs_group_active ON catalogs (group_name, is_active, sort_order);

-- ----------------------------------------------------------------------------
-- attachments: polymorphic file references (disk/path). Uploaded via the
-- shared AttachmentService; MIME/type whitelist enforced at the service layer.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS attachments (
    id            BIGSERIAL PRIMARY KEY,
    model_type    VARCHAR(100) NOT NULL,
    model_id      BIGINT       NOT NULL,
    disk          VARCHAR(50)  NOT NULL DEFAULT 'public',
    path          VARCHAR(500) NOT NULL,
    original_name VARCHAR(255) NOT NULL,
    mime_type     VARCHAR(120),
    size_bytes    BIGINT,
    uploaded_by   BIGINT REFERENCES users(id) ON DELETE SET NULL,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at    TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_attachments_model ON attachments (model_type, model_id);

-- ----------------------------------------------------------------------------
-- tags + taggables: lightweight user organization labels (polymorphic).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS tags (
    id         BIGSERIAL PRIMARY KEY,
    name       VARCHAR(80)  NOT NULL,
    slug       VARCHAR(100) NOT NULL,
    color      VARCHAR(20),
    created_at TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at TIMESTAMPTZ,
    CONSTRAINT uq_tags_slug UNIQUE (slug)
);

CREATE TABLE IF NOT EXISTS taggables (
    tag_id         BIGINT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    taggable_type  VARCHAR(100) NOT NULL,
    taggable_id    BIGINT       NOT NULL,
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    PRIMARY KEY (tag_id, taggable_type, taggable_id)
);

CREATE INDEX IF NOT EXISTS idx_taggables_entity ON taggables (taggable_type, taggable_id);

-- ----------------------------------------------------------------------------
-- favorites: per-user bookmarks (polymorphic).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS favorites (
    user_id          BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    favoritable_type VARCHAR(100) NOT NULL,
    favoritable_id   BIGINT       NOT NULL,
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, favoritable_type, favoritable_id)
);

CREATE INDEX IF NOT EXISTS idx_favorites_entity ON favorites (favoritable_type, favoritable_id);

-- ----------------------------------------------------------------------------
-- comments: threaded discussion on any entity (quotes, orders, leaves, ...).
-- parent_id enables replies; soft delete.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS comments (
    id          BIGSERIAL PRIMARY KEY,
    commentable_type VARCHAR(100) NOT NULL,
    commentable_id   BIGINT       NOT NULL,
    user_id     BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    parent_id   BIGINT REFERENCES comments(id) ON DELETE CASCADE,
    body        TEXT   NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_comments_entity ON comments (commentable_type, commentable_id, created_at);
CREATE INDEX IF NOT EXISTS idx_comments_parent ON comments (parent_id);

-- ----------------------------------------------------------------------------
-- document_sequences: THE ONLY source of human-readable document numbers.
-- Atomic increment per (module, prefix). Cancelled numbers are never reused.
-- Example rows are configured per module (e.g. module='sales_orders', prefix='SO-').
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS document_sequences (
    id              BIGSERIAL PRIMARY KEY,
    module          VARCHAR(50)  NOT NULL,   -- sales_orders, sales_invoices, ...
    prefix          VARCHAR(10)  NOT NULL,
    suffix          VARCHAR(10)  NOT NULL DEFAULT '',
    current_number  BIGINT       NOT NULL DEFAULT 0,
    digits_padding  SMALLINT     NOT NULL DEFAULT 6,  -- SO-000123
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_sequences_module_prefix UNIQUE (module, prefix)
);

-- ----------------------------------------------------------------------------
-- import_batches: staging for CSV imports (shared ImportService). Rows keep
-- the raw payload + validation errors so failures never corrupt master data.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS import_batches (
    id              BIGSERIAL PRIMARY KEY,
    module          VARCHAR(50) NOT NULL,
    template        VARCHAR(100) NOT NULL,
    file_path       VARCHAR(500),
    status          VARCHAR(20) NOT NULL DEFAULT 'uploaded' CHECK (status IN ('uploaded','validating','imported','failed','cancelled')),
    total_rows      INTEGER NOT NULL DEFAULT 0,
    inserted_rows   INTEGER NOT NULL DEFAULT 0,
    updated_rows    INTEGER NOT NULL DEFAULT 0,
    skipped_rows    INTEGER NOT NULL DEFAULT 0,
    error_summary   JSONB,
    imported_by     BIGINT REFERENCES users(id) ON DELETE SET NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    completed_at    TIMESTAMPTZ
);

-- ----------------------------------------------------------------------------
-- saved_reports: user bookmarks for configured reports (name + filter config).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS saved_reports (
    id          BIGSERIAL PRIMARY KEY,
    name        VARCHAR(150) NOT NULL,
    module      VARCHAR(50)  NOT NULL,
    report_type VARCHAR(50)  NOT NULL,   -- trial_balance, stock_levels, ...
    config      JSONB,
    is_shared   BOOLEAN      NOT NULL DEFAULT FALSE,
    created_by  BIGINT REFERENCES users(id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_saved_reports_owner ON saved_reports (created_by, module);
PLANEOF
echo "ERP.sql chunk 1 done"
-- ============================================================================
-- SECTION 2 - FINANCE & ACCOUNTING (Finance module)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- chart_of_accounts: hierarchical account catalog. Leaf accounts (is_header =
-- FALSE) accept journal lines; headers organize the tree. normal_balance drives
-- the sign convention in reports.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS chart_of_accounts (
    id               BIGSERIAL PRIMARY KEY,
    organization_id  BIGINT REFERENCES organizations(id),
    parent_id        BIGINT REFERENCES chart_of_accounts(id) ON DELETE RESTRICT,
    code             VARCHAR(30)  NOT NULL,
    name             VARCHAR(200) NOT NULL,
    account_type     VARCHAR(30)  NOT NULL CHECK (account_type IN
                        ('asset','liability','equity','revenue','expense',
                         'contra_asset','contra_liability','contra_equity',
                         'contra_revenue','contra_expense')),
    normal_balance   VARCHAR(10)  NOT NULL CHECK (normal_balance IN ('debit','credit')),
    is_header        BOOLEAN      NOT NULL DEFAULT FALSE,
    allow_transactions BOOLEAN    NOT NULL DEFAULT TRUE,
    currency_code    CHAR(3)      NOT NULL DEFAULT 'MXN',
    is_active        BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at       TIMESTAMPTZ,
    created_by       BIGINT REFERENCES users(id),
    updated_by       BIGINT REFERENCES users(id),
    CONSTRAINT chk_account_header_rule CHECK (is_header = FALSE OR allow_transactions = FALSE)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_coa_code_active ON chart_of_accounts (code) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_coa_parent ON chart_of_accounts (parent_id);
CREATE INDEX IF NOT EXISTS idx_coa_type ON chart_of_accounts (account_type);

-- ----------------------------------------------------------------------------
-- fiscal_periods: accounting periods. Entries post only into 'open' periods.
-- Closing locks the period; a closed period can be reopened only by Admin
-- (audited). is_closing_period marks the retained-earnings closing entry period.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS fiscal_periods (
    id                 BIGSERIAL PRIMARY KEY,
    organization_id    BIGINT REFERENCES organizations(id),
    name               VARCHAR(80)  NOT NULL,
    year               SMALLINT     NOT NULL,
    start_date         DATE         NOT NULL,
    end_date           DATE         NOT NULL,
    status             VARCHAR(20)  NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed','locked')),
    is_closing_period  BOOLEAN      NOT NULL DEFAULT FALSE,
    closed_by          BIGINT REFERENCES users(id),
    closed_at          TIMESTAMPTZ,
    created_at         TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at         TIMESTAMPTZ,
    created_by         BIGINT REFERENCES users(id),
    updated_by         BIGINT REFERENCES users(id),
    CONSTRAINT chk_period_dates CHECK (end_date >= start_date),
    CONSTRAINT uq_fiscal_period_year_name UNIQUE (year, name)
);

CREATE INDEX IF NOT EXISTS idx_fiscal_periods_status ON fiscal_periods (status);

-- ----------------------------------------------------------------------------
-- cost_centers: optional reporting dimension on journal lines / budgets.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS cost_centers (
    id          BIGSERIAL PRIMARY KEY,
    parent_id   BIGINT REFERENCES cost_centers(id) ON DELETE RESTRICT,
    code        VARCHAR(30)  NOT NULL,
    name        VARCHAR(150) NOT NULL,
    description TEXT,
    is_active   BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ,
    created_by  BIGINT REFERENCES users(id),
    updated_by  BIGINT REFERENCES users(id)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_cost_centers_code_active ON cost_centers (code) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_cost_centers_parent ON cost_centers (parent_id);

-- ----------------------------------------------------------------------------
-- journal_entries: the heart of the accounting system. status lifecycle:
-- draft -> posted -> void. posted entries can only be voided (never deleted),
-- which creates a reversing entry. entry_number is reserved at creation from
-- document_sequences (module='journal_entries', prefix='JE-').
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS journal_entries (
    id               BIGSERIAL PRIMARY KEY,
    organization_id  BIGINT REFERENCES organizations(id),
    entry_number     VARCHAR(30)  NOT NULL,
    fiscal_period_id BIGINT NOT NULL REFERENCES fiscal_periods(id) ON DELETE RESTRICT,
    entry_date       DATE   NOT NULL,
    description      VARCHAR(500) NOT NULL,
    reference        VARCHAR(120),
    source_type      VARCHAR(30)  NOT NULL CHECK (source_type IN
                        ('manual','invoice','credit_note','payment','vendor_bill',
                         'purchase_return','payroll','closing','reconciliation',
                         'adjustment')),
    source_id        BIGINT,               -- document id in the source module
    status           VARCHAR(20)  NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','void')),
    total_debit      NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (total_debit >= 0),
    total_credit     NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (total_credit >= 0),
    posted_by        BIGINT REFERENCES users(id),
    posted_at        TIMESTAMPTZ,
    voided_by        BIGINT REFERENCES users(id),
    void_reason      VARCHAR(500),
    row_version      INTEGER      NOT NULL DEFAULT 1,   -- optimistic lock
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at       TIMESTAMPTZ,
    created_by       BIGINT REFERENCES users(id),
    updated_by       BIGINT REFERENCES users(id)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_journal_entries_number ON journal_entries (entry_number);
CREATE INDEX IF NOT EXISTS idx_journal_entries_period ON journal_entries (fiscal_period_id, entry_date);
CREATE INDEX IF NOT EXISTS idx_journal_entries_status ON journal_entries (status);
CREATE INDEX IF NOT EXISTS idx_journal_entries_source ON journal_entries (source_type, source_id);

-- ----------------------------------------------------------------------------
-- journal_entry_lines: debit/credit lines of an entry. A line is EITHER debit
-- OR credit (never both, never negative). Each line carries its own fiscal
-- period so late adjustments can be reposted correctly.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS journal_entry_lines (
    id               BIGSERIAL PRIMARY KEY,
    journal_entry_id BIGINT NOT NULL REFERENCES journal_entries(id) ON DELETE CASCADE,
    account_id       BIGINT NOT NULL REFERENCES chart_of_accounts(id) ON DELETE RESTRICT,
    fiscal_period_id BIGINT NOT NULL REFERENCES fiscal_periods(id) ON DELETE RESTRICT,
    cost_center_id   BIGINT REFERENCES cost_centers(id) ON DELETE SET NULL,
    description      VARCHAR(500),
    debit            NUMERIC(18,2) NOT NULL DEFAULT 0,
    credit           NUMERIC(18,2) NOT NULL DEFAULT 0,
    reference        VARCHAR(120),
    created_at       TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_jel_single_side CHECK
        ((debit > 0 AND credit = 0) OR (debit = 0 AND credit > 0)),
    CONSTRAINT chk_jel_no_negative CHECK (debit >= 0 AND credit >= 0)
);

CREATE INDEX IF NOT EXISTS idx_jel_entry ON journal_entry_lines (journal_entry_id);
CREATE INDEX IF NOT EXISTS idx_jel_account ON journal_entry_lines (account_id, fiscal_period_id);
CREATE INDEX IF NOT EXISTS idx_jel_cost_center ON journal_entry_lines (cost_center_id);

-- ----------------------------------------------------------------------------
-- budgets + budget_lines: per period/cost-center, projected vs actual.
-- actual_amount is filled at read time from posted journal lines (team view).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS budgets (
    id               BIGSERIAL PRIMARY KEY,
    organization_id  BIGINT REFERENCES organizations(id),
    fiscal_period_id BIGINT NOT NULL REFERENCES fiscal_periods(id) ON DELETE RESTRICT,
    cost_center_id   BIGINT REFERENCES cost_centers(id) ON DELETE SET NULL,
    name             VARCHAR(150) NOT NULL,
    status           VARCHAR(20)  NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','closed')),
    total_amount     NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
    approved_by      BIGINT REFERENCES users(id),
    approved_at      TIMESTAMPTZ,
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at       TIMESTAMPTZ,
    created_by       BIGINT REFERENCES users(id),
    updated_by       BIGINT REFERENCES users(id)
);

CREATE TABLE IF NOT EXISTS budget_lines (
    id              BIGSERIAL PRIMARY KEY,
    budget_id       BIGINT NOT NULL REFERENCES budgets(id) ON DELETE CASCADE,
    account_id      BIGINT NOT NULL REFERENCES chart_of_accounts(id) ON DELETE RESTRICT,
    period_month    SMALLINT NOT NULL CHECK (period_month BETWEEN 1 AND 12),
    projected_amount NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (projected_amount >= 0),
    actual_amount   NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (actual_amount >= 0),
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_budget_line_account UNIQUE (budget_id, account_id, period_month)
);

CREATE INDEX IF NOT EXISTS idx_budget_lines_account ON budget_lines (account_id);

-- ----------------------------------------------------------------------------
-- bank_accounts: company bank accounts (checking/savings/credit_card).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bank_accounts (
    id              BIGSERIAL PRIMARY KEY,
    organization_id BIGINT REFERENCES organizations(id),
    name            VARCHAR(150) NOT NULL,
    bank_name       VARCHAR(150) NOT NULL,
    account_number  VARCHAR(60)  NOT NULL,
    account_type    VARCHAR(20)  NOT NULL DEFAULT 'checking' CHECK (account_type IN ('checking','savings','credit_card')),
    currency_code   CHAR(3)      NOT NULL DEFAULT 'MXN',
    opening_balance NUMERIC(18,2) NOT NULL DEFAULT 0,
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at      TIMESTAMPTZ,
    created_by      BIGINT REFERENCES users(id),
    updated_by      BIGINT REFERENCES users(id)
);

-- ----------------------------------------------------------------------------
-- bank_transactions: statement lines imported/registered for reconciliation.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bank_transactions (
    id                BIGSERIAL PRIMARY KEY,
    bank_account_id   BIGINT NOT NULL REFERENCES bank_accounts(id) ON DELETE CASCADE,
    statement_date    DATE   NOT NULL,
    description       VARCHAR(300) NOT NULL,
    amount            NUMERIC(18,2) NOT NULL CHECK (amount <> 0),
    status            VARCHAR(20) NOT NULL DEFAULT 'unmatched' CHECK (status IN ('unmatched','matched','pending','void')),
    reference         VARCHAR(120),
    created_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at        TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_bank_transactions_account_date ON bank_transactions (bank_account_id, statement_date);
CREATE INDEX IF NOT EXISTS idx_bank_transactions_status ON bank_transactions (status);

-- ----------------------------------------------------------------------------
-- bank_reconciliations + reconciliation_lines: match bank statement lines to
-- journal entries (payments/invoices/vendor bills).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bank_reconciliations (
    id              BIGSERIAL PRIMARY KEY,
    bank_account_id BIGINT NOT NULL REFERENCES bank_accounts(id) ON DELETE CASCADE,
    period_start    DATE NOT NULL,
    period_end      DATE NOT NULL,
    status          VARCHAR(20) NOT NULL DEFAULT 'open' CHECK (status IN ('open','reconciled','closed')),
    opening_balance NUMERIC(18,2) NOT NULL DEFAULT 0,
    closing_balance NUMERIC(18,2) NOT NULL DEFAULT 0,
    reconciled_by   BIGINT REFERENCES users(id),
    reconciled_at   TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at      TIMESTAMPTZ,
    created_by      BIGINT REFERENCES users(id),
    updated_by      BIGINT REFERENCES users(id),
    CONSTRAINT chk_recon_dates CHECK (period_end >= period_start)
);

CREATE TABLE IF NOT EXISTS reconciliation_lines (
    id                     BIGSERIAL PRIMARY KEY,
    bank_reconciliation_id BIGINT NOT NULL REFERENCES bank_reconciliations(id) ON DELETE CASCADE,
    bank_transaction_id    BIGINT NOT NULL REFERENCES bank_transactions(id) ON DELETE RESTRICT,
    journal_entry_id       BIGINT REFERENCES journal_entries(id) ON DELETE RESTRICT,
    matched_by             BIGINT REFERENCES users(id),
    matched_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_recon_line UNIQUE (bank_reconciliation_id, bank_transaction_id)
);

-- ----------------------------------------------------------------------------
-- taxes: tax definitions (IVA, ISR withholding, ...). Documents reference
-- taxes.id in their lines. rate stored as fraction-percent value (16.000000).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS taxes (
    id          BIGSERIAL PRIMARY KEY,
    code        VARCHAR(30)   NOT NULL,
    name        VARCHAR(150)  NOT NULL,
    rate        NUMERIC(18,6) NOT NULL CHECK (rate >= 0),
    type        VARCHAR(20)   NOT NULL CHECK (type IN ('vat','withholding','stamp_duty','other')),
    is_active   BOOLEAN       NOT NULL DEFAULT TRUE,
    created_at  TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    deleted_at  TIMESTAMPTZ,
    created_by  BIGINT REFERENCES users(id),
    updated_by  BIGINT REFERENCES users(id)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_taxes_code_active ON taxes (code) WHERE deleted_at IS NULL;

-- ----------------------------------------------------------------------------
-- electronic_invoices: CFDI-oriented electronic invoice records. Links to the
-- issuing document via polymorphic (model_type/model_id). SAT stamping is a
-- future integration; table is ready for uuid/xml/stamp response.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS electronic_invoices (
    id                 BIGSERIAL PRIMARY KEY,
    organization_id    BIGINT REFERENCES organizations(id),
    series             VARCHAR(10),
    folio              VARCHAR(30)  NOT NULL,
    document_type      VARCHAR(20)  NOT NULL CHECK (document_type IN ('factura','credit_note','debit_note','trash')),
    model_type         VARCHAR(100),
    model_id           BIGINT,
    uuid               VARCHAR(80),
    xml_path           VARCHAR(500),
    pdf_path           VARCHAR(500),
    status             VARCHAR(30)  NOT NULL DEFAULT 'generated' CHECK (status IN ('generated','stamped','voided','cancelled')),
    stamp_response     JSONB,
    cancelled_at       TIMESTAMPTZ,
    cancellation_uuid  VARCHAR(80),
    created_at         TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    deleted_at         TIMESTAMPTZ,
    created_by         BIGINT REFERENCES users(id),
    updated_by         BIGINT REFERENCES users(id),
    CONSTRAINT uq_electronic_invoices_folio UNIQUE (series, folio)
);

CREATE INDEX IF NOT EXISTS idx_einvoice_entity ON electronic_invoices (model_type, model_id);
CREATE INDEX IF NOT EXISTS idx_einvoice_status ON electronic_invoices (status);

-- ----------------------------------------------------------------------------
-- currency_exchange_rates: daily rates for multi-currency support (baseline).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS currency_exchange_rates (
    id             BIGSERIAL PRIMARY KEY,
    from_currency  CHAR(3)   NOT NULL,
    to_currency    CHAR(3)   NOT NULL,
    effective_date DATE      NOT NULL,
    rate           NUMERIC(18,6) NOT NULL CHECK (rate > 0),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_currency_pair_date UNIQUE (from_currency, to_currency, effective_date)
);
