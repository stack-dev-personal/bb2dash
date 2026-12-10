export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.17"
  }
  public: {
    Tables: {
      agent_requests: {
        Row: {
          claim_attempts: number
          claimed_at: string | null
          claimed_by: string | null
          created_at: string
          finished_at: string | null
          id: number
          kind: string
          note: string | null
          params: Json
          result: Json | null
          run_id: string | null
          scope: string | null
          state: string
          sync_run_id: number | null
        }
        Insert: {
          claim_attempts?: number
          claimed_at?: string | null
          claimed_by?: string | null
          created_at?: string
          finished_at?: string | null
          id?: never
          kind: string
          note?: string | null
          params?: Json
          result?: Json | null
          run_id?: string | null
          scope?: string | null
          state?: string
          sync_run_id?: number | null
        }
        Update: {
          claim_attempts?: number
          claimed_at?: string | null
          claimed_by?: string | null
          created_at?: string
          finished_at?: string | null
          id?: never
          kind?: string
          note?: string | null
          params?: Json
          result?: Json | null
          run_id?: string | null
          scope?: string | null
          state?: string
          sync_run_id?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "agent_requests_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "agent_requests_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      billing_checkout_sessions: {
        Row: {
          completed_at: string | null
          created_at: string
          expires_at: string
          owner_id: string
          plan_id: string
          provider: string
          provider_session_id: string
          status: string
          url: string
        }
        Insert: {
          completed_at?: string | null
          created_at?: string
          expires_at?: string
          owner_id: string
          plan_id: string
          provider: string
          provider_session_id: string
          status?: string
          url: string
        }
        Update: {
          completed_at?: string | null
          created_at?: string
          expires_at?: string
          owner_id?: string
          plan_id?: string
          provider?: string
          provider_session_id?: string
          status?: string
          url?: string
        }
        Relationships: [
          {
            foreignKeyName: "billing_checkout_sessions_plan_id_fkey"
            columns: ["plan_id"]
            isOneToOne: false
            referencedRelation: "billing_plans"
            referencedColumns: ["id"]
          },
        ]
      }
      billing_customers: {
        Row: {
          created_at: string
          owner_id: string
          provider: string
          provider_customer_id: string
        }
        Insert: {
          created_at?: string
          owner_id: string
          provider: string
          provider_customer_id: string
        }
        Update: {
          created_at?: string
          owner_id?: string
          provider?: string
          provider_customer_id?: string
        }
        Relationships: []
      }
      billing_grants: {
        Row: {
          expires_at: string | null
          granted_at: string
          owner_id: string
          plan_id: string
          reason: string
        }
        Insert: {
          expires_at?: string | null
          granted_at?: string
          owner_id: string
          plan_id: string
          reason: string
        }
        Update: {
          expires_at?: string | null
          granted_at?: string
          owner_id?: string
          plan_id?: string
          reason?: string
        }
        Relationships: [
          {
            foreignKeyName: "billing_grants_plan_id_fkey"
            columns: ["plan_id"]
            isOneToOne: false
            referencedRelation: "billing_plans"
            referencedColumns: ["id"]
          },
        ]
      }
      billing_invoices: {
        Row: {
          amount_due_cents: number
          amount_paid_cents: number
          currency: string
          hosted_invoice_url: string | null
          id: number
          invoice_created_at: string
          last_event_at: string
          number: string | null
          owner_id: string
          period_end: string | null
          period_start: string | null
          provider: string
          provider_invoice_id: string
          provider_subscription_id: string | null
          status: string
        }
        Insert: {
          amount_due_cents: number
          amount_paid_cents: number
          currency?: string
          hosted_invoice_url?: string | null
          id?: number
          invoice_created_at: string
          last_event_at: string
          number?: string | null
          owner_id: string
          period_end?: string | null
          period_start?: string | null
          provider: string
          provider_invoice_id: string
          provider_subscription_id?: string | null
          status: string
        }
        Update: {
          amount_due_cents?: number
          amount_paid_cents?: number
          currency?: string
          hosted_invoice_url?: string | null
          id?: number
          invoice_created_at?: string
          last_event_at?: string
          number?: string | null
          owner_id?: string
          period_end?: string | null
          period_start?: string | null
          provider?: string
          provider_invoice_id?: string
          provider_subscription_id?: string | null
          status?: string
        }
        Relationships: []
      }
      billing_plans: {
        Row: {
          active: boolean
          ai_modes: string[]
          ai_monthly_cap_usd_micros: number | null
          allowed_model_tiers: string[]
          billing_interval: string
          created_at: string
          currency: string
          features: string[]
          id: string
          is_public: boolean
          max_courses: number | null
          name: string
          price_cents: number
          price_lookup_key: string | null
          sort_order: number
          tagline: string
        }
        Insert: {
          active?: boolean
          ai_modes: string[]
          ai_monthly_cap_usd_micros?: number | null
          allowed_model_tiers: string[]
          billing_interval?: string
          created_at?: string
          currency?: string
          features?: string[]
          id: string
          is_public?: boolean
          max_courses?: number | null
          name: string
          price_cents: number
          price_lookup_key?: string | null
          sort_order?: number
          tagline?: string
        }
        Update: {
          active?: boolean
          ai_modes?: string[]
          ai_monthly_cap_usd_micros?: number | null
          allowed_model_tiers?: string[]
          billing_interval?: string
          created_at?: string
          currency?: string
          features?: string[]
          id?: string
          is_public?: boolean
          max_courses?: number | null
          name?: string
          price_cents?: number
          price_lookup_key?: string | null
          sort_order?: number
          tagline?: string
        }
        Relationships: []
      }
      billing_subscriptions: {
        Row: {
          cancel_at_period_end: boolean
          canceled_at: string | null
          created_at: string
          current_period_end: string | null
          current_period_start: string | null
          ended_at: string | null
          id: number
          last_event_at: string
          owner_id: string
          plan_id: string
          provider: string
          provider_customer_id: string
          provider_subscription_id: string
          status: string
          trial_end: string | null
          updated_at: string
        }
        Insert: {
          cancel_at_period_end?: boolean
          canceled_at?: string | null
          created_at?: string
          current_period_end?: string | null
          current_period_start?: string | null
          ended_at?: string | null
          id?: number
          last_event_at: string
          owner_id: string
          plan_id: string
          provider: string
          provider_customer_id: string
          provider_subscription_id: string
          status: string
          trial_end?: string | null
          updated_at?: string
        }
        Update: {
          cancel_at_period_end?: boolean
          canceled_at?: string | null
          created_at?: string
          current_period_end?: string | null
          current_period_start?: string | null
          ended_at?: string | null
          id?: number
          last_event_at?: string
          owner_id?: string
          plan_id?: string
          provider?: string
          provider_customer_id?: string
          provider_subscription_id?: string
          status?: string
          trial_end?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "billing_subscriptions_plan_id_fkey"
            columns: ["plan_id"]
            isOneToOne: false
            referencedRelation: "billing_plans"
            referencedColumns: ["id"]
          },
        ]
      }
      announcement_review_attempts: {
        Row: {
          announcement_id: number
          at: string
          request_id: number
        }
        Insert: {
          announcement_id: number
          at?: string
          request_id: number
        }
        Update: {
          announcement_id?: number
          at?: string
          request_id?: number
        }
        Relationships: [
          {
            foreignKeyName: "announcement_review_attempts_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: false
            referencedRelation: "announcements"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_attempts_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: false
            referencedRelation: "v_announcements_unread"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_attempts_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: false
            referencedRelation: "v_announcements_unreviewed"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_attempts_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "agent_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_attempts_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "v_inbox_apply_runs"
            referencedColumns: ["id"]
          },
        ]
      }
      announcement_review_writes: {
        Row: {
          action: string
          announcement_id: number
          assignment_id: string | null
          at: string
          attention_item_id: number | null
          id: number
          request_id: number | null
        }
        Insert: {
          action: string
          announcement_id: number
          assignment_id?: string | null
          at?: string
          attention_item_id?: number | null
          id?: never
          request_id?: number | null
        }
        Update: {
          action?: string
          announcement_id?: number
          assignment_id?: string | null
          at?: string
          attention_item_id?: number | null
          id?: never
          request_id?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "announcement_review_writes_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: false
            referencedRelation: "announcements"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_writes_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: false
            referencedRelation: "v_announcements_unread"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_writes_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: false
            referencedRelation: "v_announcements_unreviewed"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_writes_attention_item_id_fkey"
            columns: ["attention_item_id"]
            isOneToOne: false
            referencedRelation: "attention_items"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_writes_attention_item_id_fkey"
            columns: ["attention_item_id"]
            isOneToOne: false
            referencedRelation: "v_inbox_queue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_writes_attention_item_id_fkey"
            columns: ["attention_item_id"]
            isOneToOne: false
            referencedRelation: "v_workspace_proposals"
            referencedColumns: ["attention_item_id"]
          },
          {
            foreignKeyName: "announcement_review_writes_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "agent_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_review_writes_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "v_inbox_apply_runs"
            referencedColumns: ["id"]
          },
        ]
      }
      announcement_reviews: {
        Row: {
          announcement_id: number
          detail: Json
          modified_seen: string | null
          outcome: string
          request_id: number | null
          reviewed_at: string
          summary: string | null
        }
        Insert: {
          announcement_id: number
          detail?: Json
          modified_seen?: string | null
          outcome: string
          request_id?: number | null
          reviewed_at?: string
          summary?: string | null
        }
        Update: {
          announcement_id?: number
          detail?: Json
          modified_seen?: string | null
          outcome?: string
          request_id?: number | null
          reviewed_at?: string
          summary?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "announcement_reviews_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: true
            referencedRelation: "announcements"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_reviews_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: true
            referencedRelation: "v_announcements_unread"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_reviews_announcement_id_fkey"
            columns: ["announcement_id"]
            isOneToOne: true
            referencedRelation: "v_announcements_unreviewed"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_reviews_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "agent_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcement_reviews_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "v_inbox_apply_runs"
            referencedColumns: ["id"]
          },
        ]
      }
      announcements: {
        Row: {
          author: string | null
          bb_item_id: string | null
          body: string | null
          captured_at: string
          course_id: string
          fts: unknown
          id: number
          is_read: boolean | null
          modified_at: string | null
          posted_at: string | null
          read_at: string | null
          title: string | null
        }
        Insert: {
          author?: string | null
          bb_item_id?: string | null
          body?: string | null
          captured_at?: string
          course_id: string
          fts?: unknown
          id?: never
          is_read?: boolean | null
          modified_at?: string | null
          posted_at?: string | null
          read_at?: string | null
          title?: string | null
        }
        Update: {
          author?: string | null
          bb_item_id?: string | null
          body?: string | null
          captured_at?: string
          course_id?: string
          fts?: unknown
          id?: never
          is_read?: boolean | null
          modified_at?: string | null
          posted_at?: string | null
          read_at?: string | null
          title?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      app_settings: {
        Row: {
          gcal_calendar_id: string | null
          gcal_dirty: boolean
          gcal_enabled: boolean
          gcal_last_error: string | null
          gcal_last_push_at: string | null
          gcal_last_status: string | null
          gcal_push_request_id: number | null
          gcal_push_requested_at: string | null
          gcal_push_run_id: number | null
          ical_last_error: string | null
          ical_last_status: number | null
          ical_request_id: number | null
          ical_requested_at: string | null
          ical_url: string | null
          id: boolean
          updated_at: string
          web_base_url: string
        }
        Insert: {
          gcal_calendar_id?: string | null
          gcal_dirty?: boolean
          gcal_enabled?: boolean
          gcal_last_error?: string | null
          gcal_last_push_at?: string | null
          gcal_last_status?: string | null
          gcal_push_request_id?: number | null
          gcal_push_requested_at?: string | null
          gcal_push_run_id?: number | null
          ical_last_error?: string | null
          ical_last_status?: number | null
          ical_request_id?: number | null
          ical_requested_at?: string | null
          ical_url?: string | null
          id?: boolean
          updated_at?: string
          web_base_url?: string
        }
        Update: {
          gcal_calendar_id?: string | null
          gcal_dirty?: boolean
          gcal_enabled?: boolean
          gcal_last_error?: string | null
          gcal_last_push_at?: string | null
          gcal_last_status?: string | null
          gcal_push_request_id?: number | null
          gcal_push_requested_at?: string | null
          gcal_push_run_id?: number | null
          ical_last_error?: string | null
          ical_last_status?: number | null
          ical_request_id?: number | null
          ical_requested_at?: string | null
          ical_url?: string | null
          id?: boolean
          updated_at?: string
          web_base_url?: string
        }
        Relationships: []
      }
      assignment_progress: {
        Row: {
          assignment_id: string
          due_override: string | null
          effort_override: number | null
          est_minutes: number | null
          feedback: string | null
          graded_at: string | null
          letter: string | null
          notes: string | null
          planned_finish: string | null
          planned_start: string | null
          priority: Database["public"]["Enums"]["priority_level"]
          score: number | null
          score_max: number | null
          status: Database["public"]["Enums"]["progress_status"]
          submitted_at: string | null
          updated_at: string
        }
        Insert: {
          assignment_id: string
          due_override?: string | null
          effort_override?: number | null
          est_minutes?: number | null
          feedback?: string | null
          graded_at?: string | null
          letter?: string | null
          notes?: string | null
          planned_finish?: string | null
          planned_start?: string | null
          priority?: Database["public"]["Enums"]["priority_level"]
          score?: number | null
          score_max?: number | null
          status?: Database["public"]["Enums"]["progress_status"]
          submitted_at?: string | null
          updated_at?: string
        }
        Update: {
          assignment_id?: string
          due_override?: string | null
          effort_override?: number | null
          est_minutes?: number | null
          feedback?: string | null
          graded_at?: string | null
          letter?: string | null
          notes?: string | null
          planned_finish?: string | null
          planned_start?: string | null
          priority?: Database["public"]["Enums"]["priority_level"]
          score?: number | null
          score_max?: number | null
          status?: Database["public"]["Enums"]["progress_status"]
          submitted_at?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignment_progress_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: true
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignment_progress_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: true
            referencedRelation: "v_assignment_attempts"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "assignment_progress_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: true
            referencedRelation: "v_assignment_effort"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignment_progress_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: true
            referencedRelation: "v_assignment_grade"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "assignment_progress_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: true
            referencedRelation: "v_overdue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignment_progress_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: true
            referencedRelation: "v_upcoming"
            referencedColumns: ["id"]
          },
        ]
      }
      assignments: {
        Row: {
          available_from: string | null
          bb_column_id: string | null
          bb_item_id: string | null
          bb_last_seen: string | null
          bb_submission_status: string | null
          bb_url: string | null
          component_id: number | null
          confidence: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          created_at: string
          description: string | null
          due_at: string | null
          due_date: string | null
          due_rule: string | null
          event_end: string | null
          event_start: string | null
          group_key: string | null
          hidden_from_workload: boolean
          id: string
          is_extra_credit: boolean
          is_group: boolean
          points_possible: number | null
          recurrence: Database["public"]["Enums"]["recurrence_kind"]
          sequence_no: number | null
          series_key: string | null
          source: Database["public"]["Enums"]["data_source"]
          source_ref: string | null
          submission: Database["public"]["Enums"]["submission_channel"]
          submission_format: string | null
          title: string
          type: Database["public"]["Enums"]["assignment_type"]
          updated_at: string
        }
        Insert: {
          available_from?: string | null
          bb_column_id?: string | null
          bb_item_id?: string | null
          bb_last_seen?: string | null
          bb_submission_status?: string | null
          bb_url?: string | null
          component_id?: number | null
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          created_at?: string
          description?: string | null
          due_at?: string | null
          due_date?: string | null
          due_rule?: string | null
          event_end?: string | null
          event_start?: string | null
          group_key?: string | null
          hidden_from_workload?: boolean
          id: string
          is_extra_credit?: boolean
          is_group?: boolean
          points_possible?: number | null
          recurrence?: Database["public"]["Enums"]["recurrence_kind"]
          sequence_no?: number | null
          series_key?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          source_ref?: string | null
          submission?: Database["public"]["Enums"]["submission_channel"]
          submission_format?: string | null
          title: string
          type: Database["public"]["Enums"]["assignment_type"]
          updated_at?: string
        }
        Update: {
          available_from?: string | null
          bb_column_id?: string | null
          bb_item_id?: string | null
          bb_last_seen?: string | null
          bb_submission_status?: string | null
          bb_url?: string | null
          component_id?: number | null
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id?: string
          created_at?: string
          description?: string | null
          due_at?: string | null
          due_date?: string | null
          due_rule?: string | null
          event_end?: string | null
          event_start?: string | null
          group_key?: string | null
          hidden_from_workload?: boolean
          id?: string
          is_extra_credit?: boolean
          is_group?: boolean
          points_possible?: number | null
          recurrence?: Database["public"]["Enums"]["recurrence_kind"]
          sequence_no?: number | null
          series_key?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          source_ref?: string | null
          submission?: Database["public"]["Enums"]["submission_channel"]
          submission_format?: string | null
          title?: string
          type?: Database["public"]["Enums"]["assignment_type"]
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "assignments_component_id_fkey"
            columns: ["component_id"]
            isOneToOne: false
            referencedRelation: "grade_components"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      attention_items: {
        Row: {
          applied_at: string | null
          archived_at: string | null
          archived_by: string | null
          course_id: string | null
          decision: Json | null
          decision_filed: Json | null
          decision_filed_at: string | null
          entity: string | null
          field: string | null
          from_value: Json | null
          id: number
          kind: string
          question: string
          raised_at: string
          raised_by: number | null
          ref: string | null
          resolution: Json | null
          resolution_note: string | null
          resolved_at: string | null
          state: string
          suggested: Json | null
          to_value: Json | null
          workspace_proposal_id: number | null
        }
        Insert: {
          applied_at?: string | null
          archived_at?: string | null
          archived_by?: string | null
          course_id?: string | null
          decision?: Json | null
          decision_filed?: Json | null
          decision_filed_at?: string | null
          entity?: string | null
          field?: string | null
          from_value?: Json | null
          id?: never
          kind: string
          question: string
          raised_at?: string
          raised_by?: number | null
          ref?: string | null
          resolution?: Json | null
          resolution_note?: string | null
          resolved_at?: string | null
          state?: string
          suggested?: Json | null
          to_value?: Json | null
          workspace_proposal_id?: number | null
        }
        Update: {
          applied_at?: string | null
          archived_at?: string | null
          archived_by?: string | null
          course_id?: string | null
          decision?: Json | null
          decision_filed?: Json | null
          decision_filed_at?: string | null
          entity?: string | null
          field?: string | null
          from_value?: Json | null
          id?: never
          kind?: string
          question?: string
          raised_at?: string
          raised_by?: number | null
          ref?: string | null
          resolution?: Json | null
          resolution_note?: string | null
          resolved_at?: string | null
          state?: string
          suggested?: Json | null
          to_value?: Json | null
          workspace_proposal_id?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "attention_items_raised_by_fkey"
            columns: ["raised_by"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "attention_items_raised_by_fkey"
            columns: ["raised_by"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "attention_items_workspace_proposal_id_fkey"
            columns: ["workspace_proposal_id"]
            isOneToOne: false
            referencedRelation: "v_workspace_proposals"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "attention_items_workspace_proposal_id_fkey"
            columns: ["workspace_proposal_id"]
            isOneToOne: false
            referencedRelation: "workspace_proposals"
            referencedColumns: ["id"]
          },
        ]
      }
      bb_attempts: {
        Row: {
          attempt_id: string
          column_id: string
          course_id: string
          created_bb: string | null
          exempt: boolean | null
          feedback: string | null
          files: Json
          id: number
          modified_bb: string | null
          raw: Json
          receipt: string | null
          run_id: string
          score: number | null
          seen_at: string
          status: string | null
          student_comments: string | null
          student_submission: string | null
          submitted_bb: string | null
          sync_run_id: number | null
        }
        Insert: {
          attempt_id: string
          column_id: string
          course_id: string
          created_bb?: string | null
          exempt?: boolean | null
          feedback?: string | null
          files?: Json
          id?: never
          modified_bb?: string | null
          raw: Json
          receipt?: string | null
          run_id: string
          score?: number | null
          seen_at: string
          status?: string | null
          student_comments?: string | null
          student_submission?: string | null
          submitted_bb?: string | null
          sync_run_id?: number | null
        }
        Update: {
          attempt_id?: string
          column_id?: string
          course_id?: string
          created_bb?: string | null
          exempt?: boolean | null
          feedback?: string | null
          files?: Json
          id?: never
          modified_bb?: string | null
          raw?: Json
          receipt?: string | null
          run_id?: string
          score?: number | null
          seen_at?: string
          status?: string | null
          student_comments?: string | null
          student_submission?: string | null
          submitted_bb?: string | null
          sync_run_id?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_attempts_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_attempts_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      bb_content: {
        Row: {
          assignment_id: string | null
          bb_item_id: string
          bb_type: string | null
          body: string | null
          captured_at: string
          course_id: string
          detail: Json | null
          fts: unknown
          id: number
          item_kind: string | null
          modified_at: string | null
          parent_id: number | null
          path: string | null
          run_id: string | null
          state: string | null
          title: string
          url: string | null
        }
        Insert: {
          assignment_id?: string | null
          bb_item_id: string
          bb_type?: string | null
          body?: string | null
          captured_at?: string
          course_id: string
          detail?: Json | null
          fts?: unknown
          id?: never
          item_kind?: string | null
          modified_at?: string | null
          parent_id?: number | null
          path?: string | null
          run_id?: string | null
          state?: string | null
          title: string
          url?: string | null
        }
        Update: {
          assignment_id?: string | null
          bb_item_id?: string
          bb_type?: string | null
          body?: string | null
          captured_at?: string
          course_id?: string
          detail?: Json | null
          fts?: unknown
          id?: never
          item_kind?: string | null
          modified_at?: string | null
          parent_id?: number | null
          path?: string | null
          run_id?: string | null
          state?: string | null
          title?: string
          url?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_attempts"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_effort"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_grade"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_overdue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_upcoming"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_content_parent_id_fkey"
            columns: ["parent_id"]
            isOneToOne: false
            referencedRelation: "bb_content"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_parent_id_fkey"
            columns: ["parent_id"]
            isOneToOne: false
            referencedRelation: "v_content_tree"
            referencedColumns: ["content_id"]
          },
        ]
      }
      bb_file_pull_failures: {
        Row: {
          file_id: number
          first_at: string
          last_at: string
          reason: string
        }
        Insert: {
          file_id: number
          first_at?: string
          last_at?: string
          reason: string
        }
        Update: {
          file_id?: number
          first_at?: string
          last_at?: string
          reason?: string
        }
        Relationships: [
          {
            foreignKeyName: "bb_file_pull_failures_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: true
            referencedRelation: "bb_files"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_file_pull_failures_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: true
            referencedRelation: "v_bb_files_current"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_file_pull_failures_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: true
            referencedRelation: "v_content_tree"
            referencedColumns: ["file_id"]
          },
          {
            foreignKeyName: "bb_file_pull_failures_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: true
            referencedRelation: "v_file_layout"
            referencedColumns: ["id"]
          },
        ]
      }
      bb_file_text: {
        Row: {
          char_count: number | null
          extracted_at: string
          file_id: number
          fts: unknown
          id: number
          text: string
          unit_kind: string
          unit_no: number
        }
        Insert: {
          char_count?: number | null
          extracted_at?: string
          file_id: number
          fts?: unknown
          id?: never
          text: string
          unit_kind: string
          unit_no?: number
        }
        Update: {
          char_count?: number | null
          extracted_at?: string
          file_id?: number
          fts?: unknown
          id?: never
          text?: string
          unit_kind?: string
          unit_no?: number
        }
        Relationships: [
          {
            foreignKeyName: "bb_file_text_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: false
            referencedRelation: "bb_files"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_file_text_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: false
            referencedRelation: "v_bb_files_current"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_file_text_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: false
            referencedRelation: "v_content_tree"
            referencedColumns: ["file_id"]
          },
          {
            foreignKeyName: "bb_file_text_file_id_fkey"
            columns: ["file_id"]
            isOneToOne: false
            referencedRelation: "v_file_layout"
            referencedColumns: ["id"]
          },
        ]
      }
      bb_files: {
        Row: {
          assignment_id: string | null
          attempt_id: string | null
          bb_course_id: string
          bb_modified_at: string | null
          bucket: Database["public"]["Enums"]["file_bucket"]
          bytes: number | null
          captured_at: string
          classification_confidence: number | null
          classified_by: Database["public"]["Enums"]["classifier"] | null
          content_id: string | null
          course_id: string | null
          downloaded_at: string | null
          file_name: string
          id: number
          link_confidence: number | null
          local_path: string | null
          mime_type: string | null
          notes: string | null
          outside_url: string | null
          path: string | null
          reading_id: number | null
          run_id: string | null
          session_id: number | null
          sha256: string | null
          source_url: string | null
          storage_path: string | null
          superseded_by: number | null
          text_status: Database["public"]["Enums"]["text_status"]
          week_no: number | null
        }
        Insert: {
          assignment_id?: string | null
          attempt_id?: string | null
          bb_course_id: string
          bb_modified_at?: string | null
          bucket?: Database["public"]["Enums"]["file_bucket"]
          bytes?: number | null
          captured_at?: string
          classification_confidence?: number | null
          classified_by?: Database["public"]["Enums"]["classifier"] | null
          content_id?: string | null
          course_id?: string | null
          downloaded_at?: string | null
          file_name: string
          id?: never
          link_confidence?: number | null
          local_path?: string | null
          mime_type?: string | null
          notes?: string | null
          outside_url?: string | null
          path?: string | null
          reading_id?: number | null
          run_id?: string | null
          session_id?: number | null
          sha256?: string | null
          source_url?: string | null
          storage_path?: string | null
          superseded_by?: number | null
          text_status?: Database["public"]["Enums"]["text_status"]
          week_no?: number | null
        }
        Update: {
          assignment_id?: string | null
          attempt_id?: string | null
          bb_course_id?: string
          bb_modified_at?: string | null
          bucket?: Database["public"]["Enums"]["file_bucket"]
          bytes?: number | null
          captured_at?: string
          classification_confidence?: number | null
          classified_by?: Database["public"]["Enums"]["classifier"] | null
          content_id?: string | null
          course_id?: string | null
          downloaded_at?: string | null
          file_name?: string
          id?: never
          link_confidence?: number | null
          local_path?: string | null
          mime_type?: string | null
          notes?: string | null
          outside_url?: string | null
          path?: string | null
          reading_id?: number | null
          run_id?: string | null
          session_id?: number | null
          sha256?: string | null
          source_url?: string | null
          storage_path?: string | null
          superseded_by?: number | null
          text_status?: Database["public"]["Enums"]["text_status"]
          week_no?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_attempts"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_effort"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_grade"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_overdue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_upcoming"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_reading_id_fkey"
            columns: ["reading_id"]
            isOneToOne: false
            referencedRelation: "readings"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_session_id_fkey"
            columns: ["session_id"]
            isOneToOne: false
            referencedRelation: "sessions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "bb_files"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "v_bb_files_current"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "v_content_tree"
            referencedColumns: ["file_id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "v_file_layout"
            referencedColumns: ["id"]
          },
        ]
      }
      bb_gradebook: {
        Row: {
          aggregation: string | null
          attempts_left: number | null
          calc_type: string | null
          category_id: string | null
          column_id: string
          column_kind: string
          content_id: string | null
          course_id: string
          display_grade: string | null
          display_score: number | null
          due_at: string | null
          effective_score: number | null
          feedback: string | null
          grades_released: boolean | null
          id: number
          is_calc: boolean
          is_exempt: boolean | null
          is_override: boolean | null
          is_total: boolean
          last_attempt_created: string | null
          last_attempt_score: number | null
          last_attempt_status: string | null
          last_attempt_submitted: string | null
          manual_score: number | null
          multiple_attempts: number | null
          name: string
          position: number | null
          possible: number | null
          raw: Json
          run_id: string
          seen_at: string
          submission_status: string | null
          sync_run_id: number | null
          visible: boolean | null
        }
        Insert: {
          aggregation?: string | null
          attempts_left?: number | null
          calc_type?: string | null
          category_id?: string | null
          column_id: string
          column_kind: string
          content_id?: string | null
          course_id: string
          display_grade?: string | null
          display_score?: number | null
          due_at?: string | null
          effective_score?: number | null
          feedback?: string | null
          grades_released?: boolean | null
          id?: never
          is_calc?: boolean
          is_exempt?: boolean | null
          is_override?: boolean | null
          is_total?: boolean
          last_attempt_created?: string | null
          last_attempt_score?: number | null
          last_attempt_status?: string | null
          last_attempt_submitted?: string | null
          manual_score?: number | null
          multiple_attempts?: number | null
          name: string
          position?: number | null
          possible?: number | null
          raw: Json
          run_id: string
          seen_at: string
          submission_status?: string | null
          sync_run_id?: number | null
          visible?: boolean | null
        }
        Update: {
          aggregation?: string | null
          attempts_left?: number | null
          calc_type?: string | null
          category_id?: string | null
          column_id?: string
          column_kind?: string
          content_id?: string | null
          course_id?: string
          display_grade?: string | null
          display_score?: number | null
          due_at?: string | null
          effective_score?: number | null
          feedback?: string | null
          grades_released?: boolean | null
          id?: never
          is_calc?: boolean
          is_exempt?: boolean | null
          is_override?: boolean | null
          is_total?: boolean
          last_attempt_created?: string | null
          last_attempt_score?: number | null
          last_attempt_status?: string | null
          last_attempt_submitted?: string | null
          manual_score?: number | null
          multiple_attempts?: number | null
          name?: string
          position?: number | null
          possible?: number | null
          raw?: Json
          run_id?: string
          seen_at?: string
          submission_status?: string | null
          sync_run_id?: number | null
          visible?: boolean | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      bb_material_history: {
        Row: {
          bb_file_id: number | null
          bb_item_id: string
          change: string
          changed_fields: string[] | null
          course_id: string
          entity: string
          file_name: string
          id: number
          path: string | null
          recorded_at: string
          run_id: string
          seen_at: string
          title: string
        }
        Insert: {
          bb_file_id?: number | null
          bb_item_id: string
          change: string
          changed_fields?: string[] | null
          course_id: string
          entity: string
          file_name?: string
          id?: never
          path?: string | null
          recorded_at?: string
          run_id: string
          seen_at: string
          title: string
        }
        Update: {
          bb_file_id?: number | null
          bb_item_id?: string
          change?: string
          changed_fields?: string[] | null
          course_id?: string
          entity?: string
          file_name?: string
          id?: never
          path?: string | null
          recorded_at?: string
          run_id?: string
          seen_at?: string
          title?: string
        }
        Relationships: [
          {
            foreignKeyName: "bb_material_history_bb_file_id_fkey"
            columns: ["bb_file_id"]
            isOneToOne: false
            referencedRelation: "bb_files"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_material_history_bb_file_id_fkey"
            columns: ["bb_file_id"]
            isOneToOne: false
            referencedRelation: "v_bb_files_current"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_material_history_bb_file_id_fkey"
            columns: ["bb_file_id"]
            isOneToOne: false
            referencedRelation: "v_content_tree"
            referencedColumns: ["file_id"]
          },
          {
            foreignKeyName: "bb_material_history_bb_file_id_fkey"
            columns: ["bb_file_id"]
            isOneToOne: false
            referencedRelation: "v_file_layout"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_material_history_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_material_history_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_material_history_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_material_history_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      bb_raw: {
        Row: {
          bb_course_id: string | null
          bytes: number | null
          captured_at: string
          id: number
          kind: string
          payload: Json
          run_id: string
        }
        Insert: {
          bb_course_id?: string | null
          bytes?: number | null
          captured_at?: string
          id?: never
          kind: string
          payload: Json
          run_id: string
        }
        Update: {
          bb_course_id?: string | null
          bytes?: number | null
          captured_at?: string
          id?: never
          kind?: string
          payload?: Json
          run_id?: string
        }
        Relationships: []
      }
      bb_text_embeddings: {
        Row: {
          embedded_at: string
          embedding: string
          id: number
          model: string
          part_no: number
          part_range: unknown
          text_id: number
        }
        Insert: {
          embedded_at?: string
          embedding: string
          id?: never
          model: string
          part_no?: number
          part_range?: unknown
          text_id: number
        }
        Update: {
          embedded_at?: string
          embedding?: string
          id?: never
          model?: string
          part_no?: number
          part_range?: unknown
          text_id?: number
        }
        Relationships: [
          {
            foreignKeyName: "bb_text_embeddings_text_id_fkey"
            columns: ["text_id"]
            isOneToOne: false
            referencedRelation: "bb_file_text"
            referencedColumns: ["id"]
          },
        ]
      }
      calendar_events: {
        Row: {
          calendar_id: string
          content_hash: string
          etag: string | null
          event_id: string
          last_error: string | null
          last_pushed_at: string
          ref_id: string
          source: string
          state: string
          updated_at: string
        }
        Insert: {
          calendar_id: string
          content_hash: string
          etag?: string | null
          event_id: string
          last_error?: string | null
          last_pushed_at?: string
          ref_id: string
          source?: string
          state?: string
          updated_at?: string
        }
        Update: {
          calendar_id?: string
          content_hash?: string
          etag?: string | null
          event_id?: string
          last_error?: string | null
          last_pushed_at?: string
          ref_id?: string
          source?: string
          state?: string
          updated_at?: string
        }
        Relationships: []
      }
      calendar_push_runs: {
        Row: {
          counts: Json
          error: string | null
          finished_at: string | null
          id: number
          started_at: string
          status: string
          trigger: string
        }
        Insert: {
          counts?: Json
          error?: string | null
          finished_at?: string | null
          id?: never
          started_at?: string
          status?: string
          trigger: string
        }
        Update: {
          counts?: Json
          error?: string | null
          finished_at?: string | null
          id?: never
          started_at?: string
          status?: string
          trigger?: string
        }
        Relationships: []
      }
      course_maps: {
        Row: {
          course_id: string
          id: number
          map: Json
          mapped_at: string
          notes: string | null
          version: number
        }
        Insert: {
          course_id: string
          id?: never
          map: Json
          mapped_at?: string
          notes?: string | null
          version: number
        }
        Update: {
          course_id?: string
          id?: never
          map?: Json
          mapped_at?: string
          notes?: string | null
          version?: number
        }
        Relationships: [
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      course_staff: {
        Row: {
          bb_user_id: string | null
          course_id: string
          email: string | null
          id: number
          name: string
          notes: string | null
          office: string | null
          office_hours: string | null
          phone: string | null
          role: Database["public"]["Enums"]["staff_role"]
          source: Database["public"]["Enums"]["data_source"]
        }
        Insert: {
          bb_user_id?: string | null
          course_id: string
          email?: string | null
          id?: never
          name: string
          notes?: string | null
          office?: string | null
          office_hours?: string | null
          phone?: string | null
          role: Database["public"]["Enums"]["staff_role"]
          source?: Database["public"]["Enums"]["data_source"]
        }
        Update: {
          bb_user_id?: string | null
          course_id?: string
          email?: string | null
          id?: never
          name?: string
          notes?: string | null
          office?: string | null
          office_hours?: string | null
          phone?: string | null
          role?: Database["public"]["Enums"]["staff_role"]
          source?: Database["public"]["Enums"]["data_source"]
        }
        Relationships: [
          {
            foreignKeyName: "course_staff_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "course_staff_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "course_staff_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "course_staff_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      courses: {
        Row: {
          bb_batch_uid: string | null
          bb_course_id: string
          bb_group_id: string | null
          bb_group_set_id: string | null
          bb_id: string | null
          bb_membership_id: string | null
          bb_url: string | null
          card_note: string | null
          created_at: string
          credits: number | null
          group_notes: string | null
          id: string
          kind: Database["public"]["Enums"]["course_kind"]
          location: string | null
          notes: string | null
          number: string
          parent_course_id: string | null
          section: string
          source: Database["public"]["Enums"]["data_source"]
          subject: string
          syllabus_path: string | null
          syllabus_status: Database["public"]["Enums"]["syllabus_status"]
          term_id: string
          title_bb: string
          title_short: string
          updated_at: string
        }
        Insert: {
          bb_batch_uid?: string | null
          bb_course_id: string
          bb_group_id?: string | null
          bb_group_set_id?: string | null
          bb_id?: string | null
          bb_membership_id?: string | null
          bb_url?: string | null
          card_note?: string | null
          created_at?: string
          credits?: number | null
          group_notes?: string | null
          id: string
          kind?: Database["public"]["Enums"]["course_kind"]
          location?: string | null
          notes?: string | null
          number: string
          parent_course_id?: string | null
          section: string
          source?: Database["public"]["Enums"]["data_source"]
          subject: string
          syllabus_path?: string | null
          syllabus_status?: Database["public"]["Enums"]["syllabus_status"]
          term_id: string
          title_bb: string
          title_short: string
          updated_at?: string
        }
        Update: {
          bb_batch_uid?: string | null
          bb_course_id?: string
          bb_group_id?: string | null
          bb_group_set_id?: string | null
          bb_id?: string | null
          bb_membership_id?: string | null
          bb_url?: string | null
          card_note?: string | null
          created_at?: string
          credits?: number | null
          group_notes?: string | null
          id?: string
          kind?: Database["public"]["Enums"]["course_kind"]
          location?: string | null
          notes?: string | null
          number?: string
          parent_course_id?: string | null
          section?: string
          source?: Database["public"]["Enums"]["data_source"]
          subject?: string
          syllabus_path?: string | null
          syllabus_status?: Database["public"]["Enums"]["syllabus_status"]
          term_id?: string
          title_bb?: string
          title_short?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "courses_parent_course_id_fkey"
            columns: ["parent_course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "courses_parent_course_id_fkey"
            columns: ["parent_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "courses_parent_course_id_fkey"
            columns: ["parent_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "courses_parent_course_id_fkey"
            columns: ["parent_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "courses_term_id_fkey"
            columns: ["term_id"]
            isOneToOne: false
            referencedRelation: "terms"
            referencedColumns: ["id"]
          },
        ]
      }
      effort_base: {
        Row: {
          base: number
          category: string
          glyph: string
          in_workload: boolean
          type: Database["public"]["Enums"]["assignment_type"]
        }
        Insert: {
          base: number
          category: string
          glyph: string
          in_workload?: boolean
          type: Database["public"]["Enums"]["assignment_type"]
        }
        Update: {
          base?: number
          category?: string
          glyph?: string
          in_workload?: boolean
          type?: Database["public"]["Enums"]["assignment_type"]
        }
        Relationships: []
      }
      grade_column_links: {
        Row: {
          column_id: string
          component_id: number | null
          course_id: string
          excluded: boolean
          updated_at: string
        }
        Insert: {
          column_id: string
          component_id?: number | null
          course_id: string
          excluded?: boolean
          updated_at?: string
        }
        Update: {
          column_id?: string
          component_id?: number | null
          course_id?: string
          excluded?: boolean
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "grade_column_links_component_id_fkey"
            columns: ["component_id"]
            isOneToOne: false
            referencedRelation: "grade_components"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "grade_column_links_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "grade_column_links_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_column_links_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_column_links_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      grade_components: {
        Row: {
          aggregation: Database["public"]["Enums"]["aggregation_rule"]
          code: string
          confidence: Database["public"]["Enums"]["confidence_level"]
          count_expected: number | null
          course_id: string
          drop_lowest: number
          id: number
          is_extra_credit: boolean
          name: string
          normalize_to: number | null
          notes: string | null
          parent_id: number | null
          points: number | null
          rank_weights: Json | null
          source: Database["public"]["Enums"]["data_source"]
          weight_pct: number | null
        }
        Insert: {
          aggregation?: Database["public"]["Enums"]["aggregation_rule"]
          code: string
          confidence?: Database["public"]["Enums"]["confidence_level"]
          count_expected?: number | null
          course_id: string
          drop_lowest?: number
          id?: never
          is_extra_credit?: boolean
          name: string
          normalize_to?: number | null
          notes?: string | null
          parent_id?: number | null
          points?: number | null
          rank_weights?: Json | null
          source?: Database["public"]["Enums"]["data_source"]
          weight_pct?: number | null
        }
        Update: {
          aggregation?: Database["public"]["Enums"]["aggregation_rule"]
          code?: string
          confidence?: Database["public"]["Enums"]["confidence_level"]
          count_expected?: number | null
          course_id?: string
          drop_lowest?: number
          id?: never
          is_extra_credit?: boolean
          name?: string
          normalize_to?: number | null
          notes?: string | null
          parent_id?: number | null
          points?: number | null
          rank_weights?: Json | null
          source?: Database["public"]["Enums"]["data_source"]
          weight_pct?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "grade_components_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "grade_components_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_components_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_components_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_components_parent_id_fkey"
            columns: ["parent_id"]
            isOneToOne: false
            referencedRelation: "grade_components"
            referencedColumns: ["id"]
          },
        ]
      }
      grade_scenarios: {
        Row: {
          course_id: string
          item_scores: Json
          target_letter: string | null
          updated_at: string
        }
        Insert: {
          course_id: string
          item_scores?: Json
          target_letter?: string | null
          updated_at?: string
        }
        Update: {
          course_id?: string
          item_scores?: Json
          target_letter?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "grade_scenarios_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "grade_scenarios_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_scenarios_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grade_scenarios_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      grading_schemes: {
        Row: {
          ai_policy: string | null
          confidence: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          graded_out_of: number | null
          late_policy: string | null
          letter_scale: Json | null
          method: Database["public"]["Enums"]["grading_method"]
          notes: string | null
          source: Database["public"]["Enums"]["data_source"]
          total_points: number | null
        }
        Insert: {
          ai_policy?: string | null
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          graded_out_of?: number | null
          late_policy?: string | null
          letter_scale?: Json | null
          method?: Database["public"]["Enums"]["grading_method"]
          notes?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          total_points?: number | null
        }
        Update: {
          ai_policy?: string | null
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id?: string
          graded_out_of?: number | null
          late_policy?: string | null
          letter_scale?: Json | null
          method?: Database["public"]["Enums"]["grading_method"]
          notes?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          total_points?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "grading_schemes_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "grading_schemes_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grading_schemes_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "grading_schemes_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: true
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      inbox_apply_holds: {
        Row: {
          held_at: string
          item_id: number
          request_id: number
          resolved_at: string | null
        }
        Insert: {
          held_at?: string
          item_id: number
          request_id: number
          resolved_at?: string | null
        }
        Update: {
          held_at?: string
          item_id?: number
          request_id?: number
          resolved_at?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "inbox_apply_holds_item_id_fkey"
            columns: ["item_id"]
            isOneToOne: true
            referencedRelation: "attention_items"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inbox_apply_holds_item_id_fkey"
            columns: ["item_id"]
            isOneToOne: true
            referencedRelation: "v_inbox_queue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inbox_apply_holds_item_id_fkey"
            columns: ["item_id"]
            isOneToOne: true
            referencedRelation: "v_workspace_proposals"
            referencedColumns: ["attention_item_id"]
          },
        ]
      }
      inbox_apply_writes: {
        Row: {
          id: number
          item_id: number
          new_row: Json
          old_row: Json | null
          op: string
          request_id: number | null
          row_key: string | null
          table_name: string
          written_at: string
        }
        Insert: {
          id?: never
          item_id: number
          new_row: Json
          old_row?: Json | null
          op: string
          request_id?: number | null
          row_key?: string | null
          table_name: string
          written_at?: string
        }
        Update: {
          id?: never
          item_id?: number
          new_row?: Json
          old_row?: Json | null
          op?: string
          request_id?: number | null
          row_key?: string | null
          table_name?: string
          written_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "inbox_apply_writes_item_id_fkey"
            columns: ["item_id"]
            isOneToOne: false
            referencedRelation: "attention_items"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inbox_apply_writes_item_id_fkey"
            columns: ["item_id"]
            isOneToOne: false
            referencedRelation: "v_inbox_queue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inbox_apply_writes_item_id_fkey"
            columns: ["item_id"]
            isOneToOne: false
            referencedRelation: "v_workspace_proposals"
            referencedColumns: ["attention_item_id"]
          },
          {
            foreignKeyName: "inbox_apply_writes_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "agent_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inbox_apply_writes_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "v_inbox_apply_runs"
            referencedColumns: ["id"]
          },
        ]
      }
      meetings: {
        Row: {
          confidence: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          day_of_week: number
          end_time: string | null
          ends_on: string | null
          id: number
          location: string | null
          source: Database["public"]["Enums"]["data_source"]
          start_time: string | null
          starts_on: string | null
        }
        Insert: {
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          day_of_week: number
          end_time?: string | null
          ends_on?: string | null
          id?: never
          location?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          start_time?: string | null
          starts_on?: string | null
        }
        Update: {
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id?: string
          day_of_week?: number
          end_time?: string | null
          ends_on?: string | null
          id?: never
          location?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          start_time?: string | null
          starts_on?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "meetings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "meetings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "meetings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "meetings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      planner_event_series: {
        Row: {
          created_at: string
          freq: string
          id: string
          until_date: string
        }
        Insert: {
          created_at?: string
          freq: string
          id?: string
          until_date: string
        }
        Update: {
          created_at?: string
          freq?: string
          id?: string
          until_date?: string
        }
        Relationships: []
      }
      planner_events: {
        Row: {
          all_day: boolean
          course_id: string | null
          created_at: string
          done: boolean | null
          ends_at: string
          id: string
          kind: Database["public"]["Enums"]["planner_event_kind"]
          location: string | null
          location_kind: string | null
          notes: string | null
          series_detached: boolean
          series_id: string | null
          starts_at: string
          time_zone: string
          title: string
          updated_at: string
        }
        Insert: {
          all_day?: boolean
          course_id?: string | null
          created_at?: string
          done?: boolean | null
          ends_at: string
          id?: string
          kind: Database["public"]["Enums"]["planner_event_kind"]
          location?: string | null
          location_kind?: string | null
          notes?: string | null
          series_detached?: boolean
          series_id?: string | null
          starts_at: string
          time_zone?: string
          title: string
          updated_at?: string
        }
        Update: {
          all_day?: boolean
          course_id?: string | null
          created_at?: string
          done?: boolean | null
          ends_at?: string
          id?: string
          kind?: Database["public"]["Enums"]["planner_event_kind"]
          location?: string | null
          location_kind?: string | null
          notes?: string | null
          series_detached?: boolean
          series_id?: string | null
          starts_at?: string
          time_zone?: string
          title?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "planner_events_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "planner_events_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "planner_events_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "planner_events_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "planner_events_series_id_fkey"
            columns: ["series_id"]
            isOneToOne: false
            referencedRelation: "planner_event_series"
            referencedColumns: ["id"]
          },
        ]
      }
      reading_progress: {
        Row: {
          notes: string | null
          reading_id: number
          status: Database["public"]["Enums"]["progress_status"]
          updated_at: string
        }
        Insert: {
          notes?: string | null
          reading_id: number
          status?: Database["public"]["Enums"]["progress_status"]
          updated_at?: string
        }
        Update: {
          notes?: string | null
          reading_id?: number
          status?: Database["public"]["Enums"]["progress_status"]
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "reading_progress_reading_id_fkey"
            columns: ["reading_id"]
            isOneToOne: true
            referencedRelation: "readings"
            referencedColumns: ["id"]
          },
        ]
      }
      readings: {
        Row: {
          citation: string
          confidence: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          for_date: string | null
          id: number
          notes: string | null
          on_blackboard: boolean
          required: boolean
          source: Database["public"]["Enums"]["data_source"]
          topic: string | null
          url: string | null
          week_no: number | null
        }
        Insert: {
          citation: string
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id: string
          for_date?: string | null
          id?: never
          notes?: string | null
          on_blackboard?: boolean
          required?: boolean
          source?: Database["public"]["Enums"]["data_source"]
          topic?: string | null
          url?: string | null
          week_no?: number | null
        }
        Update: {
          citation?: string
          confidence?: Database["public"]["Enums"]["confidence_level"]
          course_id?: string
          for_date?: string | null
          id?: never
          notes?: string | null
          on_blackboard?: boolean
          required?: boolean
          source?: Database["public"]["Enums"]["data_source"]
          topic?: string | null
          url?: string | null
          week_no?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "readings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "readings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "readings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "readings_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      sessions: {
        Row: {
          confidence: Database["public"]["Enums"]["confidence_level"]
          counts_attendance: boolean | null
          course_id: string
          id: number
          kind: Database["public"]["Enums"]["session_kind"]
          notes: string | null
          session_date: string
          source: Database["public"]["Enums"]["data_source"]
          topic: string | null
          week_no: number | null
        }
        Insert: {
          confidence?: Database["public"]["Enums"]["confidence_level"]
          counts_attendance?: boolean | null
          course_id: string
          id?: never
          kind?: Database["public"]["Enums"]["session_kind"]
          notes?: string | null
          session_date: string
          source?: Database["public"]["Enums"]["data_source"]
          topic?: string | null
          week_no?: number | null
        }
        Update: {
          confidence?: Database["public"]["Enums"]["confidence_level"]
          counts_attendance?: boolean | null
          course_id?: string
          id?: never
          kind?: Database["public"]["Enums"]["session_kind"]
          notes?: string | null
          session_date?: string
          source?: Database["public"]["Enums"]["data_source"]
          topic?: string | null
          week_no?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "sessions_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "sessions_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "sessions_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "sessions_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      sync_runs: {
        Row: {
          finished_at: string | null
          id: number
          interrupted_at: string | null
          notes: string | null
          ran_at: string
          run_id: string | null
          scope: string | null
          source: Database["public"]["Enums"]["data_source"]
          started_at: string | null
          status: string
          summary: Json | null
          trigger: string | null
        }
        Insert: {
          finished_at?: string | null
          id?: never
          interrupted_at?: string | null
          notes?: string | null
          ran_at?: string
          run_id?: string | null
          scope?: string | null
          source: Database["public"]["Enums"]["data_source"]
          started_at?: string | null
          status?: string
          summary?: Json | null
          trigger?: string | null
        }
        Update: {
          finished_at?: string | null
          id?: never
          interrupted_at?: string | null
          notes?: string | null
          ran_at?: string
          run_id?: string | null
          scope?: string | null
          source?: Database["public"]["Enums"]["data_source"]
          started_at?: string | null
          status?: string
          summary?: Json | null
          trigger?: string | null
        }
        Relationships: []
      }
      sync_stage_runs: {
        Row: {
          counts: Json
          course_id: string | null
          error: string | null
          finished_at: string | null
          id: number
          stage: string
          started_at: string
          status: string
          sync_run_id: number
        }
        Insert: {
          counts?: Json
          course_id?: string | null
          error?: string | null
          finished_at?: string | null
          id?: never
          stage: string
          started_at?: string
          status: string
          sync_run_id: number
        }
        Update: {
          counts?: Json
          course_id?: string | null
          error?: string | null
          finished_at?: string | null
          id?: never
          stage?: string
          started_at?: string
          status?: string
          sync_run_id?: number
        }
        Relationships: [
          {
            foreignKeyName: "sync_stage_runs_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "sync_stage_runs_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "sync_stage_runs_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "sync_stage_runs_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "sync_stage_runs_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "sync_stage_runs_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      terms: {
        Row: {
          end_date: string
          id: string
          name: string
          notes: string | null
          start_date: string
        }
        Insert: {
          end_date: string
          id: string
          name: string
          notes?: string | null
          start_date: string
        }
        Update: {
          end_date?: string
          id?: string
          name?: string
          notes?: string | null
          start_date?: string
        }
        Relationships: []
      }
      workspace_conversation_state: {
        Row: {
          conversation_id: string
          job_claimed_at: string | null
          job_claimed_by: string | null
          job_failures: number
          memory_opt_out: boolean
          memory_written_at: string | null
          rolling_summary: string | null
          summarised_through: string | null
        }
        Insert: {
          conversation_id: string
          job_claimed_at?: string | null
          job_claimed_by?: string | null
          job_failures?: number
          memory_opt_out?: boolean
          memory_written_at?: string | null
          rolling_summary?: string | null
          summarised_through?: string | null
        }
        Update: {
          conversation_id?: string
          job_claimed_at?: string | null
          job_claimed_by?: string | null
          job_failures?: number
          memory_opt_out?: boolean
          memory_written_at?: string | null
          rolling_summary?: string | null
          summarised_through?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "workspace_conversation_state_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: true
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_conversations: {
        Row: {
          archived: boolean
          claude_session_id: string | null
          created_at: string
          id: string
          title: string
          updated_at: string
        }
        Insert: {
          archived?: boolean
          claude_session_id?: string | null
          created_at?: string
          id?: string
          title: string
          updated_at?: string
        }
        Update: {
          archived?: boolean
          claude_session_id?: string | null
          created_at?: string
          id?: string
          title?: string
          updated_at?: string
        }
        Relationships: []
      }
      workspace_document_text: {
        Row: {
          document_id: number
          embedded_at: string | null
          fts: unknown
          id: number
          text: string
          unit_kind: string
          unit_no: number
        }
        Insert: {
          document_id: number
          embedded_at?: string | null
          fts?: unknown
          id?: never
          text: string
          unit_kind: string
          unit_no?: number
        }
        Update: {
          document_id?: number
          embedded_at?: string | null
          fts?: unknown
          id?: never
          text?: string
          unit_kind?: string
          unit_no?: number
        }
        Relationships: [
          {
            foreignKeyName: "workspace_document_text_document_id_fkey"
            columns: ["document_id"]
            isOneToOne: false
            referencedRelation: "v_workspace_memory"
            referencedColumns: ["document_id"]
          },
          {
            foreignKeyName: "workspace_document_text_document_id_fkey"
            columns: ["document_id"]
            isOneToOne: false
            referencedRelation: "workspace_documents"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_documents: {
        Row: {
          attempts: number
          byte_size: number | null
          claimed_at: string | null
          claimed_by: string | null
          conversation_id: string | null
          course_id: string | null
          created_at: string
          error_code: string | null
          id: number
          kind: string
          mime: string | null
          sha256: string | null
          signed_url: string | null
          signed_url_expires_at: string | null
          state: string
          storage_key: string | null
          title: string
          updated_at: string
        }
        Insert: {
          attempts?: number
          byte_size?: number | null
          claimed_at?: string | null
          claimed_by?: string | null
          conversation_id?: string | null
          course_id?: string | null
          created_at?: string
          error_code?: string | null
          id?: never
          kind: string
          mime?: string | null
          sha256?: string | null
          signed_url?: string | null
          signed_url_expires_at?: string | null
          state?: string
          storage_key?: string | null
          title: string
          updated_at?: string
        }
        Update: {
          attempts?: number
          byte_size?: number | null
          claimed_at?: string | null
          claimed_by?: string | null
          conversation_id?: string | null
          course_id?: string | null
          created_at?: string
          error_code?: string | null
          id?: never
          kind?: string
          mime?: string | null
          sha256?: string | null
          signed_url?: string | null
          signed_url_expires_at?: string | null
          state?: string
          storage_key?: string | null
          title?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_documents_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: false
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_documents_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_documents_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "workspace_documents_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "workspace_documents_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      workspace_ingest_heartbeat: {
        Row: {
          id: number
          polled_at: string
          runner: string
        }
        Insert: {
          id: number
          polled_at: string
          runner: string
        }
        Update: {
          id?: number
          polled_at?: string
          runner?: string
        }
        Relationships: []
      }
      workspace_messages: {
        Row: {
          content: string
          conversation_id: string
          cost_usd: number | null
          created_at: string
          duration_ms: number | null
          error_code: string | null
          finished: boolean
          id: string
          model: string | null
          parent_message_id: string | null
          provider: string | null
          request_id: number | null
          role: string
          tier: string | null
          tool_calls: Json
        }
        Insert: {
          content?: string
          conversation_id: string
          cost_usd?: number | null
          created_at?: string
          duration_ms?: number | null
          error_code?: string | null
          finished?: boolean
          id?: string
          model?: string | null
          parent_message_id?: string | null
          provider?: string | null
          request_id?: number | null
          role: string
          tier?: string | null
          tool_calls?: Json
        }
        Update: {
          content?: string
          conversation_id?: string
          cost_usd?: number | null
          created_at?: string
          duration_ms?: number | null
          error_code?: string | null
          finished?: boolean
          id?: string
          model?: string | null
          parent_message_id?: string | null
          provider?: string | null
          request_id?: number | null
          role?: string
          tier?: string | null
          tool_calls?: Json
        }
        Relationships: [
          {
            foreignKeyName: "workspace_messages_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: false
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_messages_parent_message_id_fkey"
            columns: ["parent_message_id"]
            isOneToOne: false
            referencedRelation: "workspace_messages"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_messages_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_profile: {
        Row: {
          about_me: string
          id: number
          memory_since: string | null
          updated_at: string
        }
        Insert: {
          about_me?: string
          id: number
          memory_since?: string | null
          updated_at?: string
        }
        Update: {
          about_me?: string
          id?: number
          memory_since?: string | null
          updated_at?: string
        }
        Relationships: []
      }
      workspace_proposals: {
        Row: {
          approved_value: Json | null
          conversation_id: string
          course_id: string | null
          created_at: string
          decided_at: string | null
          expires_at: string
          field: string
          id: number
          label: string
          new_value: Json
          old_value: Json | null
          reason: string
          request_id: number
          row_id: string
          state: string
          target: string
        }
        Insert: {
          approved_value?: Json | null
          conversation_id: string
          course_id?: string | null
          created_at?: string
          decided_at?: string | null
          expires_at?: string
          field: string
          id?: never
          label: string
          new_value: Json
          old_value?: Json | null
          reason: string
          request_id: number
          row_id: string
          state?: string
          target: string
        }
        Update: {
          approved_value?: Json | null
          conversation_id?: string
          course_id?: string | null
          created_at?: string
          decided_at?: string | null
          expires_at?: string
          field?: string
          id?: never
          label?: string
          new_value?: Json
          old_value?: Json | null
          reason?: string
          request_id?: number
          row_id?: string
          state?: string
          target?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_proposals_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: false
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_proposals_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_request_attachments: {
        Row: {
          document_id: number | null
          file_id: number | null
          kind: string
          ord: number
          request_id: number
        }
        Insert: {
          document_id?: number | null
          file_id?: number | null
          kind: string
          ord: number
          request_id: number
        }
        Update: {
          document_id?: number | null
          file_id?: number | null
          kind?: string
          ord?: number
          request_id?: number
        }
        Relationships: [
          {
            foreignKeyName: "workspace_request_attachments_document_id_fkey"
            columns: ["document_id"]
            isOneToOne: false
            referencedRelation: "v_workspace_memory"
            referencedColumns: ["document_id"]
          },
          {
            foreignKeyName: "workspace_request_attachments_document_id_fkey"
            columns: ["document_id"]
            isOneToOne: false
            referencedRelation: "workspace_documents"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_request_attachments_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_request_options: {
        Row: {
          course_display_id: string | null
          course_ids: string[] | null
          depth: string
          format: string
          request_id: number
          routine_id: string | null
        }
        Insert: {
          course_display_id?: string | null
          course_ids?: string[] | null
          depth?: string
          format?: string
          request_id: number
          routine_id?: string | null
        }
        Update: {
          course_display_id?: string | null
          course_ids?: string[] | null
          depth?: string
          format?: string
          request_id?: number
          routine_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "workspace_request_options_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: true
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_request_options_routine_id_fkey"
            columns: ["routine_id"]
            isOneToOne: false
            referencedRelation: "workspace_routines"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_requests: {
        Row: {
          attempts: number
          claimed_at: string | null
          claimed_by: string | null
          conversation_id: string
          created_at: string
          error_code: string | null
          finished_at: string | null
          id: number
          state: string
          user_message_id: string
        }
        Insert: {
          attempts?: number
          claimed_at?: string | null
          claimed_by?: string | null
          conversation_id: string
          created_at?: string
          error_code?: string | null
          finished_at?: string | null
          id?: never
          state?: string
          user_message_id: string
        }
        Update: {
          attempts?: number
          claimed_at?: string | null
          claimed_by?: string | null
          conversation_id?: string
          created_at?: string
          error_code?: string | null
          finished_at?: string | null
          id?: never
          state?: string
          user_message_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_requests_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: false
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_requests_user_message_id_fkey"
            columns: ["user_message_id"]
            isOneToOne: false
            referencedRelation: "workspace_messages"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_routines: {
        Row: {
          description: string
          enabled: boolean
          grp: string
          id: string
          instructions: string
          needs: string
          sort: number
          title: string
        }
        Insert: {
          description: string
          enabled?: boolean
          grp: string
          id: string
          instructions: string
          needs: string
          sort?: number
          title: string
        }
        Update: {
          description?: string
          enabled?: boolean
          grp?: string
          id?: string
          instructions?: string
          needs?: string
          sort?: number
          title?: string
        }
        Relationships: []
      }
      workspace_runner_beats: {
        Row: {
          polled_at: string
          runner: string
        }
        Insert: {
          polled_at: string
          runner: string
        }
        Update: {
          polled_at?: string
          runner?: string
        }
        Relationships: []
      }
      workspace_runner_heartbeat: {
        Row: {
          id: number
          polled_at: string
          runner: string
        }
        Insert: {
          id: number
          polled_at: string
          runner: string
        }
        Update: {
          id?: number
          polled_at?: string
          runner?: string
        }
        Relationships: []
      }
      workspace_sources: {
        Row: {
          course_id: string | null
          doc_text_id: number | null
          document_id: number | null
          file_id: number | null
          kind: string
          ord: number
          origin: string
          request_id: number
          similarity: number | null
          text_id: number | null
          title: string | null
          unit_kind: string | null
          unit_no: number | null
        }
        Insert: {
          course_id?: string | null
          doc_text_id?: number | null
          document_id?: number | null
          file_id?: number | null
          kind: string
          ord: number
          origin: string
          request_id: number
          similarity?: number | null
          text_id?: number | null
          title?: string | null
          unit_kind?: string | null
          unit_no?: number | null
        }
        Update: {
          course_id?: string | null
          doc_text_id?: number | null
          document_id?: number | null
          file_id?: number | null
          kind?: string
          ord?: number
          origin?: string
          request_id?: number
          similarity?: number | null
          text_id?: number | null
          title?: string | null
          unit_kind?: string | null
          unit_no?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "workspace_sources_document_id_fkey"
            columns: ["document_id"]
            isOneToOne: false
            referencedRelation: "v_workspace_memory"
            referencedColumns: ["document_id"]
          },
          {
            foreignKeyName: "workspace_sources_document_id_fkey"
            columns: ["document_id"]
            isOneToOne: false
            referencedRelation: "workspace_documents"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_sources_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_text_embeddings: {
        Row: {
          embedded_at: string
          embedding: string
          id: number
          model: string
          part_no: number
          part_range: unknown
          text_id: number
        }
        Insert: {
          embedded_at?: string
          embedding: string
          id?: never
          model: string
          part_no?: number
          part_range?: unknown
          text_id: number
        }
        Update: {
          embedded_at?: string
          embedding?: string
          id?: never
          model?: string
          part_no?: number
          part_range?: unknown
          text_id?: number
        }
        Relationships: [
          {
            foreignKeyName: "workspace_text_embeddings_text_id_fkey"
            columns: ["text_id"]
            isOneToOne: false
            referencedRelation: "workspace_document_text"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_turns: {
        Row: {
          attachments: Json
          created_at: string
          depth: string
          feed_rows: number
          found_n: number
          memory_n: number
          passages_n: number
          plan_cost_usd: number | null
          plan_ms: number | null
          plan_state: string
          prompt_bytes: number | null
          request_id: number
          retrieval_ms: number | null
          retrieval_state: string
          tier: string
        }
        Insert: {
          attachments?: Json
          created_at?: string
          depth: string
          feed_rows?: number
          found_n?: number
          memory_n?: number
          passages_n?: number
          plan_cost_usd?: number | null
          plan_ms?: number | null
          plan_state: string
          prompt_bytes?: number | null
          request_id: number
          retrieval_ms?: number | null
          retrieval_state: string
          tier: string
        }
        Update: {
          attachments?: Json
          created_at?: string
          depth?: string
          feed_rows?: number
          found_n?: number
          memory_n?: number
          passages_n?: number
          plan_cost_usd?: number | null
          plan_ms?: number | null
          plan_state?: string
          prompt_bytes?: number | null
          request_id?: number
          retrieval_ms?: number | null
          retrieval_state?: string
          tier?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_turns_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: true
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
        ]
      }
    }
    Views: {
      v_announcements_unread: {
        Row: {
          author: string | null
          course: string | null
          course_id: string | null
          id: number | null
          modified_at: string | null
          posted_at: string | null
          read_at: string | null
          title: string | null
        }
        Relationships: [
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_announcements_unreviewed: {
        Row: {
          bb_item_id: string | null
          captured_at: string | null
          course_id: string | null
          edited_since_review: boolean | null
          id: number | null
          modified_at: string | null
          posted_at: string | null
          title: string | null
        }
        Relationships: [
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "announcements_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_assignment_attempts: {
        Row: {
          assignment_id: string | null
          attempt_id: string | null
          attempt_no: number | null
          attempts_allowed: number | null
          column_id: string | null
          course_id: string | null
          created_bb: string | null
          exempt: boolean | null
          feedback: string | null
          files: Json | null
          modified_bb: string | null
          receipt: string | null
          score: number | null
          seen_at: string | null
          status: string | null
          student_comments: string | null
          student_submission: string | null
          submitted_bb: string | null
        }
        Relationships: [
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_assignment_effort: {
        Row: {
          category: string | null
          course_id: string | null
          course_qualifies: boolean | null
          effort: number | null
          effort_source: string | null
          glyph: string | null
          id: string | null
          in_workload: boolean | null
          is_override: boolean | null
          med: number | null
          multiplier_applied: boolean | null
          points_n: number | null
        }
        Relationships: [
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_assignment_grade: {
        Row: {
          aggregation: string | null
          assignment_id: string | null
          attempts_left: number | null
          calc_type: string | null
          category_id: string | null
          column_id: string | null
          column_kind: string | null
          content_id: string | null
          counts_toward_grade: boolean | null
          course_id: string | null
          display_grade: string | null
          display_score: number | null
          due_at: string | null
          effective_score: number | null
          feedback: string | null
          gradebook_id: number | null
          grades_released: boolean | null
          is_calc: boolean | null
          is_exempt: boolean | null
          is_override: boolean | null
          is_total: boolean | null
          last_attempt_created: string | null
          last_attempt_score: number | null
          last_attempt_status: string | null
          last_attempt_submitted: string | null
          linked_assignments: number | null
          manual_score: number | null
          multiple_attempts: number | null
          name: string | null
          points_possible: number | null
          position: number | null
          possible: number | null
          run_id: string | null
          seen_at: string | null
          submission_status: string | null
          sync_run_id: number | null
          title: string | null
          type: Database["public"]["Enums"]["assignment_type"] | null
          visible: boolean | null
        }
        Relationships: [
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      v_attempts_latest: {
        Row: {
          attempt_id: string | null
          column_id: string | null
          course_id: string | null
          created_bb: string | null
          exempt: boolean | null
          feedback: string | null
          files: Json | null
          id: number | null
          modified_bb: string | null
          receipt: string | null
          run_id: string | null
          score: number | null
          seen_at: string | null
          status: string | null
          student_comments: string | null
          student_submission: string | null
          submitted_bb: string | null
          sync_run_id: number | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_attempts_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_attempts_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_attempts_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      v_bb_files_current: {
        Row: {
          assignment_id: string | null
          attempt_id: string | null
          bb_course_id: string | null
          bb_modified_at: string | null
          bucket: Database["public"]["Enums"]["file_bucket"] | null
          bytes: number | null
          captured_at: string | null
          classification_confidence: number | null
          classified_by: Database["public"]["Enums"]["classifier"] | null
          content_id: string | null
          course_id: string | null
          downloaded_at: string | null
          file_name: string | null
          id: number | null
          link_confidence: number | null
          local_path: string | null
          mime_type: string | null
          notes: string | null
          outside_url: string | null
          path: string | null
          reading_id: number | null
          run_id: string | null
          session_id: number | null
          sha256: string | null
          source_url: string | null
          storage_path: string | null
          superseded_by: number | null
          text_status: Database["public"]["Enums"]["text_status"] | null
          week_no: number | null
        }
        Insert: {
          assignment_id?: string | null
          attempt_id?: string | null
          bb_course_id?: string | null
          bb_modified_at?: string | null
          bucket?: Database["public"]["Enums"]["file_bucket"] | null
          bytes?: number | null
          captured_at?: string | null
          classification_confidence?: number | null
          classified_by?: Database["public"]["Enums"]["classifier"] | null
          content_id?: string | null
          course_id?: string | null
          downloaded_at?: string | null
          file_name?: string | null
          id?: number | null
          link_confidence?: number | null
          local_path?: string | null
          mime_type?: string | null
          notes?: string | null
          outside_url?: string | null
          path?: string | null
          reading_id?: number | null
          run_id?: string | null
          session_id?: number | null
          sha256?: string | null
          source_url?: string | null
          storage_path?: string | null
          superseded_by?: number | null
          text_status?: Database["public"]["Enums"]["text_status"] | null
          week_no?: number | null
        }
        Update: {
          assignment_id?: string | null
          attempt_id?: string | null
          bb_course_id?: string | null
          bb_modified_at?: string | null
          bucket?: Database["public"]["Enums"]["file_bucket"] | null
          bytes?: number | null
          captured_at?: string | null
          classification_confidence?: number | null
          classified_by?: Database["public"]["Enums"]["classifier"] | null
          content_id?: string | null
          course_id?: string | null
          downloaded_at?: string | null
          file_name?: string | null
          id?: number | null
          link_confidence?: number | null
          local_path?: string | null
          mime_type?: string | null
          notes?: string | null
          outside_url?: string | null
          path?: string | null
          reading_id?: number | null
          run_id?: string | null
          session_id?: number | null
          sha256?: string | null
          source_url?: string | null
          storage_path?: string | null
          superseded_by?: number | null
          text_status?: Database["public"]["Enums"]["text_status"] | null
          week_no?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_attempts"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_effort"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_grade"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_overdue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_upcoming"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_reading_id_fkey"
            columns: ["reading_id"]
            isOneToOne: false
            referencedRelation: "readings"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_session_id_fkey"
            columns: ["session_id"]
            isOneToOne: false
            referencedRelation: "sessions"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "bb_files"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "v_bb_files_current"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "v_content_tree"
            referencedColumns: ["file_id"]
          },
          {
            foreignKeyName: "bb_files_superseded_by_fkey"
            columns: ["superseded_by"]
            isOneToOne: false
            referencedRelation: "v_file_layout"
            referencedColumns: ["id"]
          },
        ]
      }
      v_calendar_push_items: {
        Row: {
          absent_from_blackboard: boolean | null
          all_day: boolean | null
          assignment_id: string | null
          course_code: string | null
          course_id: string | null
          done: boolean | null
          due_at: string | null
          due_date: string | null
          end_date: string | null
          ends_at: string | null
          event_at: string | null
          event_id: string | null
          kind: string | null
          kind_label: string | null
          location: string | null
          location_kind: string | null
          notes: string | null
          points_possible: number | null
          ref_id: string | null
          source: string | null
          start_date: string | null
          starts_at: string | null
          status: string | null
          summary: string | null
          time_zone: string | null
          title: string | null
          type: string | null
          week_start: string | null
        }
        Relationships: []
      }
      v_content_tree: {
        Row: {
          assignment_id: string | null
          bb_item_id: string | null
          bb_type: string | null
          bucket: string | null
          content_id: number | null
          course_id: string | null
          depth: number | null
          file_id: number | null
          file_name: string | null
          item_kind: string | null
          missing_since: string | null
          modified_at: string | null
          notes: string | null
          parent_id: number | null
          path: string | null
          state: string | null
          storage_path: string | null
          title: string | null
          url: string | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_attempts"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_effort"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_grade"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_overdue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_upcoming"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_content_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_content_parent_id_fkey"
            columns: ["parent_id"]
            isOneToOne: false
            referencedRelation: "bb_content"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_content_parent_id_fkey"
            columns: ["parent_id"]
            isOneToOne: false
            referencedRelation: "v_content_tree"
            referencedColumns: ["content_id"]
          },
        ]
      }
      v_course_corpus: {
        Row: {
          bucket: Database["public"]["Enums"]["file_bucket"] | null
          course_id: string | null
          files: number | null
          stored: number | null
          title_short: string | null
          with_text: number | null
        }
        Relationships: []
      }
      v_course_display: {
        Row: {
          bb_url: string | null
          card_note: string | null
          code: string | null
          display_id: string | null
          meetings: Json | null
          room_disputed: boolean | null
          shell_ids: string[] | null
          title: string | null
        }
        Relationships: []
      }
      v_course_grade: {
        Row: {
          course_id: string | null
          gradebook_seen_at: string | null
          graded_item_count: number | null
          has_gradebook: boolean | null
          has_total: boolean | null
          item_count: number | null
          total_column_id: string | null
          total_display_grade: string | null
          total_effective_score: number | null
          total_name: string | null
          total_possible: number | null
          total_seen_at: string | null
        }
        Relationships: []
      }
      v_course_map_latest: {
        Row: {
          course_id: string | null
          map: Json | null
          mapped_at: string | null
          version: number | null
        }
        Relationships: [
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "course_maps_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_course_points_median: {
        Row: {
          course_id: string | null
          display_course_id: string | null
          med: number | null
          n: number | null
          qualifies: boolean | null
        }
        Relationships: []
      }
      v_course_stream: {
        Row: {
          body: string | null
          course_id: string | null
          meta: Json | null
          post_kind: string | null
          posted_at: string | null
          ref_id: string | null
          ref_kind: string | null
          title: string | null
        }
        Relationships: []
      }
      v_data_freshness: {
        Row: {
          fresh_as_of: string | null
          last_attempt_at: string | null
          last_attempt_failed: boolean | null
          stage: string | null
        }
        Relationships: []
      }
      v_embedding_status: {
        Row: {
          course_id: string | null
          embedding_rows: number | null
          last_embedded: string | null
          text_units: number | null
          units_embedded: number | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_file_layout: {
        Row: {
          assignment_id: string | null
          bucket: Database["public"]["Enums"]["file_bucket"] | null
          course_id: string | null
          file_name: string | null
          id: number | null
          local_path: string | null
          local_relpath: string | null
          needs_move: boolean | null
          relpath: string | null
          storage_key: string | null
          storage_path: string | null
          week_no: number | null
        }
        Insert: {
          assignment_id?: string | null
          bucket?: Database["public"]["Enums"]["file_bucket"] | null
          course_id?: string | null
          file_name?: string | null
          id?: number | null
          local_path?: string | null
          local_relpath?: never
          needs_move?: never
          relpath?: never
          storage_key?: never
          storage_path?: string | null
          week_no?: number | null
        }
        Update: {
          assignment_id?: string | null
          bucket?: Database["public"]["Enums"]["file_bucket"] | null
          course_id?: string | null
          file_name?: string | null
          id?: number | null
          local_path?: string | null
          local_relpath?: never
          needs_move?: never
          relpath?: never
          storage_key?: never
          storage_path?: string | null
          week_no?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "assignments"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_attempts"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_effort"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_assignment_grade"
            referencedColumns: ["assignment_id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_overdue"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_assignment_id_fkey"
            columns: ["assignment_id"]
            isOneToOne: false
            referencedRelation: "v_upcoming"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_files_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_grade_model_items: {
        Row: {
          assignment_id: string | null
          column_id: string | null
          column_kind: string | null
          component_id: number | null
          due_at: string | null
          excluded: boolean | null
          is_exempt: boolean | null
          is_extra_credit: boolean | null
          item_key: string | null
          link_confidence: string | null
          link_source: string | null
          name: string | null
          possible: number | null
          scheme_course_id: string | null
          score: number | null
          seen_at: string | null
          shell_course_id: string | null
        }
        Relationships: []
      }
      v_grade_model_total: {
        Row: {
          bb_running: boolean | null
          column_id: string | null
          name: string | null
          possible: number | null
          scheme_course_id: string | null
          score: number | null
          seen_at: string | null
          shell_course_id: string | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_gradebook_history: {
        Row: {
          column_id: string | null
          name: string | null
          possible: number | null
          previous_score: number | null
          run_id: string | null
          score: number | null
          seen_at: string | null
          shell_course_id: string | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["shell_course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_gradebook_latest: {
        Row: {
          aggregation: string | null
          assignment_id: string | null
          attempts_left: number | null
          calc_type: string | null
          category_id: string | null
          column_id: string | null
          column_kind: string | null
          content_id: string | null
          counts_toward_grade: boolean | null
          course_id: string | null
          display_grade: string | null
          display_score: number | null
          due_at: string | null
          effective_score: number | null
          feedback: string | null
          grades_released: boolean | null
          id: number | null
          is_calc: boolean | null
          is_exempt: boolean | null
          is_override: boolean | null
          is_total: boolean | null
          last_attempt_created: string | null
          last_attempt_score: number | null
          last_attempt_status: string | null
          last_attempt_submitted: string | null
          linked_assignments: number | null
          manual_score: number | null
          multiple_attempts: number | null
          name: string | null
          position: number | null
          possible: number | null
          run_id: string | null
          seen_at: string | null
          submission_status: string | null
          sync_run_id: number | null
          visible: boolean | null
        }
        Relationships: [
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "bb_gradebook_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "bb_gradebook_sync_run_id_fkey"
            columns: ["sync_run_id"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      v_inbox_apply_runs: {
        Row: {
          after_request: number | null
          archived_count: number | null
          claimed_at: string | null
          claimed_by: string | null
          claude_started: boolean | null
          created_at: string | null
          error_code: string | null
          filed_by: string | null
          finished_at: string | null
          id: number | null
          skip_ids: number[] | null
          state: string | null
        }
        Insert: {
          after_request?: never
          archived_count?: never
          claimed_at?: string | null
          claimed_by?: string | null
          claude_started?: never
          created_at?: string | null
          error_code?: never
          filed_by?: never
          finished_at?: string | null
          id?: number | null
          skip_ids?: never
          state?: string | null
        }
        Update: {
          after_request?: never
          archived_count?: never
          claimed_at?: string | null
          claimed_by?: string | null
          claude_started?: never
          created_at?: string | null
          error_code?: never
          filed_by?: never
          finished_at?: string | null
          id?: number | null
          skip_ids?: never
          state?: string | null
        }
        Relationships: []
      }
      v_inbox_queue: {
        Row: {
          accept: string | null
          applied_at: string | null
          course_id: string | null
          entity: string | null
          feedback: string | null
          field: string | null
          from_value: Json | null
          has_note: boolean | null
          id: number | null
          kind: string | null
          question: string | null
          raised_at: string | null
          raised_by_sync_run: number | null
          ref: string | null
          resolution: Json | null
          resolved_at: string | null
          state: string | null
          suggested: Json | null
          to_value: Json | null
          was_applied: boolean | null
        }
        Insert: {
          accept?: never
          applied_at?: string | null
          course_id?: string | null
          entity?: string | null
          feedback?: string | null
          field?: string | null
          from_value?: Json | null
          has_note?: never
          id?: number | null
          kind?: string | null
          question?: string | null
          raised_at?: string | null
          raised_by_sync_run?: number | null
          ref?: string | null
          resolution?: Json | null
          resolved_at?: string | null
          state?: string | null
          suggested?: Json | null
          to_value?: Json | null
          was_applied?: never
        }
        Update: {
          accept?: never
          applied_at?: string | null
          course_id?: string | null
          entity?: string | null
          feedback?: string | null
          field?: string | null
          from_value?: Json | null
          has_note?: never
          id?: number | null
          kind?: string | null
          question?: string | null
          raised_at?: string | null
          raised_by_sync_run?: number | null
          ref?: string | null
          resolution?: Json | null
          resolved_at?: string | null
          state?: string | null
          suggested?: Json | null
          to_value?: Json | null
          was_applied?: never
        }
        Relationships: [
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "attention_items_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "attention_items_raised_by_fkey"
            columns: ["raised_by_sync_run"]
            isOneToOne: false
            referencedRelation: "sync_runs"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "attention_items_raised_by_fkey"
            columns: ["raised_by_sync_run"]
            isOneToOne: false
            referencedRelation: "v_sync_status"
            referencedColumns: ["id"]
          },
        ]
      }
      v_overdue: {
        Row: {
          course_id: string | null
          due_at: string | null
          due_date: string | null
          id: string | null
          status: Database["public"]["Enums"]["progress_status"] | null
          title: string | null
          title_short: string | null
          type: Database["public"]["Enums"]["assignment_type"] | null
        }
        Relationships: [
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_scheduler_heartbeat: {
        Row: {
          consecutive_failures: number | null
          cron_jobname: string | null
          job: string | null
          last_error: string | null
          last_ok_at: string | null
          last_tick_at: string | null
          stage: string | null
          tick_seconds: number | null
        }
        Relationships: []
      }
      v_sync_status: {
        Row: {
          finished_at: string | null
          freshness: Json | null
          id: number | null
          interrupted: boolean | null
          notes: string | null
          open_attention: Json | null
          run_id: string | null
          started_at: string | null
          status: string | null
          streams: Json | null
          summary: Json | null
          trigger: string | null
        }
        Relationships: []
      }
      v_upcoming: {
        Row: {
          confidence: Database["public"]["Enums"]["confidence_level"] | null
          course_id: string | null
          due_at: string | null
          due_date: string | null
          due_rule: string | null
          id: string | null
          points_possible: number | null
          priority: Database["public"]["Enums"]["priority_level"] | null
          status: Database["public"]["Enums"]["progress_status"] | null
          title: string | null
          title_short: string | null
          type: Database["public"]["Enums"]["assignment_type"] | null
        }
        Relationships: [
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "courses"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_corpus"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_grade"
            referencedColumns: ["course_id"]
          },
          {
            foreignKeyName: "assignments_course_id_fkey"
            columns: ["course_id"]
            isOneToOne: false
            referencedRelation: "v_course_points_median"
            referencedColumns: ["course_id"]
          },
        ]
      }
      v_work_items: {
        Row: {
          bb_due_at: string | null
          category: string | null
          confidence: string | null
          course_id: string | null
          due_at: string | null
          due_on: string | null
          due_overridden: boolean | null
          due_rule: string | null
          effort: number | null
          effort_source: string | null
          glyph: string | null
          in_workload: boolean | null
          is_override: boolean | null
          item_id: string | null
          item_kind: string | null
          multiplier_applied: boolean | null
          points_possible: number | null
          priority: string | null
          sequence_no: number | null
          series_key: string | null
          status: string | null
          submission: string | null
          suggested_start: string | null
          title: string | null
          type: string | null
          undated: boolean | null
        }
        Relationships: []
      }
      v_workspace_index_status: {
        Row: {
          course_files_text_pending: number | null
          course_last_embedded: string | null
          course_units_indexed: number | null
          course_units_waiting: number | null
          ingest_polled_age_seconds: number | null
          memory_failed: number | null
          memory_indexed: number | null
          memory_waiting: number | null
          upload_links_expired: number | null
          uploads_deleting: number | null
          uploads_failed: number | null
          uploads_indexed: number | null
          uploads_waiting: number | null
        }
        Relationships: []
      }
      v_workspace_memory: {
        Row: {
          conversation_id: string | null
          created_at: string | null
          document_id: number | null
          state: string | null
          summary: string | null
          updated_at: string | null
        }
        Relationships: [
          {
            foreignKeyName: "workspace_documents_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: false
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
        ]
      }
      v_workspace_proposals: {
        Row: {
          approved_value: Json | null
          attention_item_id: number | null
          attention_state: string | null
          conversation_id: string | null
          course_id: string | null
          created_at: string | null
          decided_at: string | null
          effective_state: string | null
          expires_at: string | null
          field: string | null
          id: number | null
          label: string | null
          new_value: Json | null
          old_value: Json | null
          reason: string | null
          request_id: number | null
          row_id: string | null
          state: string | null
          target: string | null
        }
        Relationships: [
          {
            foreignKeyName: "workspace_proposals_conversation_id_fkey"
            columns: ["conversation_id"]
            isOneToOne: false
            referencedRelation: "workspace_conversations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "workspace_proposals_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "workspace_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      v_workspace_runner_proof: {
        Row: {
          definer_functions: number | null
          executes_propose: boolean | null
          relations_checked: number | null
          relations_granted: number | null
        }
        Relationships: []
      }
      v_workspace_status: {
        Row: {
          alive_runners: string[] | null
          oldest_open_at: string | null
          open_requests: number | null
          polled_age_seconds: number | null
          polled_at: string | null
          runner: string | null
          runners_alive: number | null
        }
        Relationships: []
      }
      v_workspace_store_proof: {
        Row: {
          extension_ok: boolean | null
          extension_schema: string | null
          extension_version: string | null
          foreign_servers: number | null
          foreign_tables: number | null
          link_extensions: number | null
          no_links_ok: boolean | null
          store_functions_that_call_out: number | null
          vector_columns: string | null
          vector_columns_ok: boolean | null
          vector_indexes: string | null
          vector_indexes_ok: boolean | null
        }
        Relationships: []
      }
    }
    Functions: {
      announcement_review_check_quote: {
        Args: {
          p_body_n: string
          p_entry: Json
          p_for: string
          p_needs_value: boolean
          p_title_n: string
        }
        Returns: undefined
      }
      announcement_review_claim: {
        Args: never
        Returns: {
          created_at: string
          id: number
          params: Json
        }[]
      }
      announcement_review_close: {
        Args: { p_request: number; p_result: Json; p_state: string }
        Returns: number
      }
      announcement_review_is_iso_time: {
        Args: { p_text: string }
        Returns: boolean
      }
      announcement_review_is_own_claim: {
        Args: { p_request: number }
        Returns: boolean
      }
      announcement_review_norm: { Args: { p_text: string }; Returns: string }
      announcement_review_prepare: {
        Args: { p_request: number }
        Returns: Json
      }
      announcement_review_quote_has_value: {
        Args: { p_quote: string }
        Returns: boolean
      }
      announcement_review_record: {
        Args: { p_announcement: number; p_decision: Json; p_request: number }
        Returns: Json
      }
      announcement_review_skip: {
        Args: { p_announcement: number; p_request: number; p_why: string }
        Returns: boolean
      }
      announcement_review_text: {
        Args: { p_key: string; p_max: number; p_obj: Json; p_required: boolean }
        Returns: string
      }
      announcement_singular: { Args: { p_text: string }; Returns: string }
      announcement_slug: { Args: { p_text: string }; Returns: string }
      app_owner: { Args: never; Returns: string }
      apply_resolutions: { Args: never; Returns: Json }
      archive_attention_item: {
        Args: { p_by?: string; p_decision: Json; p_id: number }
        Returns: {
          applied_at: string | null
          archived_at: string | null
          archived_by: string | null
          course_id: string | null
          decision: Json | null
          decision_filed: Json | null
          decision_filed_at: string | null
          entity: string | null
          field: string | null
          from_value: Json | null
          id: number
          kind: string
          question: string
          raised_at: string
          raised_by: number | null
          ref: string | null
          resolution: Json | null
          resolution_note: string | null
          resolved_at: string | null
          state: string
          suggested: Json | null
          to_value: Json | null
          workspace_proposal_id: number | null
        }
        SetofOptions: {
          from: "*"
          to: "attention_items"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      assignment_bb_url: {
        Args: { p_course_id: string; p_item_id: string }
        Returns: string
      }
      attention_answered: {
        Args: {
          p_course_id: string
          p_field: string
          p_kind: string
          p_ref: string
        }
        Returns: boolean
      }
      attention_keep_stands: {
        Args: {
          p_course_id: string
          p_field: string
          p_ref: string
          p_to: Json
        }
        Returns: boolean
      }
      bb_abs_url: { Args: { p_url: string }; Returns: string }
      bb_assignment_type: {
        Args: { p_name: string }
        Returns: Database["public"]["Enums"]["assignment_type"]
      }
      bb_content_detail_merge: {
        Args: {
          p_new: Json
          p_new_item_id: string
          p_old: Json
          p_old_item_id: string
        }
        Returns: Json
      }
      bb_content_path_history: {
        Args: {
          p_new: Json
          p_new_path: string
          p_old: Json
          p_old_path: string
        }
        Returns: Json
      }
      bb_date_in_term: { Args: { p_ts: string }; Returns: boolean }
      bb_file_is_outside_link: {
        Args: { p_source_url: string }
        Returns: boolean
      }
      bb_file_relpath: { Args: { p_file_id: number }; Returns: string }
      bb_file_storage_key: { Args: { p_relpath: string }; Returns: string }
      bb_jarray: { Args: { p: Json }; Returns: Json }
      bb_resolve_course: { Args: { p_bb_course_id: string }; Returns: string }
      bb_slug: { Args: { p_text: string }; Returns: string }
      bb_staff_role: {
        Args: { p_identifier: string }
        Returns: Database["public"]["Enums"]["staff_role"]
      }
      bind_announcement_rows: { Args: { p_run_id: string }; Returns: Json }
      calendar_event_id: { Args: { p_assignment_id: string }; Returns: string }
      calendar_push_now: { Args: never; Returns: undefined }
      calendar_push_tick: { Args: never; Returns: Json }
      calendar_secret_set: {
        Args: { p_name: string; p_value: string }
        Returns: undefined
      }
      calendar_secrets: {
        Args: never
        Returns: {
          name: string
          secret: string
        }[]
      }
      class_day_knowledge_check: {
        Args: {
          p_course_id: string
          p_due_at: string
          p_name: string
          p_possible: number
        }
        Returns: Json
      }
      classify_bb_file: {
        Args: { p_mime: string; p_name: string; p_path: string }
        Returns: Database["public"]["Enums"]["file_bucket"]
      }
      close_cleared_gaps: {
        Args: { p_sync_run_id: number; p_trigger: string }
        Returns: Json
      }
      file_lecture_no: {
        Args: { p_file_name: string; p_path: string }
        Returns: number
      }
      file_week_no: {
        Args: { p_course_id: string; p_file_name: string; p_path: string }
        Returns: number
      }
      hybrid_search_file_text: {
        Args: {
          p_course?: string
          p_include_superseded?: boolean
          p_limit?: number
          p_min_similarity?: number
          p_model?: string
          q: string
          query_embedding: string
          rrf_k?: number
        }
        Returns: {
          bucket: Database["public"]["Enums"]["file_bucket"]
          course_id: string
          file_id: number
          file_name: string
          part_no: number
          score: number
          similarity: number
          snippet: string
          snippet_source: string
          text_id: number
          unit_kind: string
          unit_no: number
        }[]
      }
      hybrid_search_workspace_text: {
        Args: {
          p_courses?: string[]
          p_kinds?: string[]
          p_limit?: number
          p_min_similarity?: number
          p_model?: string
          q: string
          query_embedding: string
          rrf_k?: number
        }
        Returns: {
          course_id: string
          document_id: number
          kind: string
          part_no: number
          passage: string
          score: number
          similarity: number
          text_id: number
          title: string
          unit_kind: string
          unit_no: number
          written_at: string
        }[]
      }
      ical_collect: { Args: never; Returns: Json }
      ical_poll: { Args: never; Returns: Json }
      inbox_accept_question: {
        Args: { p_label: string; p_run: string }
        Returns: number
      }
      inbox_apply_archive: {
        Args: { p_decision: Json; p_item: number; p_request: number }
        Returns: boolean
      }
      inbox_apply_begin_item: {
        Args: { p_item: number; p_request: number }
        Returns: boolean
      }
      inbox_apply_claim: {
        Args: never
        Returns: {
          created_at: string
          id: number
          params: Json
        }[]
      }
      inbox_apply_close: {
        Args: { p_request: number; p_result: Json; p_state: string }
        Returns: number
      }
      inbox_apply_held_items: { Args: never; Returns: number[] }
      inbox_apply_is_own_claim: {
        Args: { p_request: number }
        Returns: boolean
      }
      inbox_apply_prepare: { Args: { p_request: number }; Returns: Json }
      inbox_apply_run_facts: { Args: { p_request: number }; Returns: Json }
      inbox_decision_filed: {
        Args: { p_filed: Json; p_id: number }
        Returns: boolean
      }
      inbox_decision_logged: {
        Args: { p_id: number; p_log_path: string }
        Returns: boolean
      }
      inbox_decision_skipped: {
        Args: { p_id: number; p_why: string }
        Returns: boolean
      }
      inbox_decisions_unfiled: {
        Args: { p_limit?: number }
        Returns: {
          applied_at: string
          archived_at: string
          archived_by: string
          course_id: string
          decision: Json
          entity: string
          field: string
          id: number
          kind: string
          question: string
          ref: string
          resolution: Json
          resolution_note: string
          resolved_at: string
        }[]
      }
      inbox_decisions_unlogged: {
        Args: { p_limit?: number }
        Returns: {
          applied_at: string
          archived_at: string
          archived_by: string
          course_id: string
          decision: Json
          entity: string
          field: string
          id: number
          kind: string
          question: string
          ref: string
          resolution: Json
          resolution_note: string
          resolved_at: string
        }[]
      }
      link_file_sessions: { Args: { p_sync_run_id: number }; Returns: Json }
      link_reading_files: { Args: { p_sync_run_id: number }; Returns: Json }
      billing_entitlements: {
        Args: { p_user?: string }
        Returns: {
          ai_modes: string[]
          ai_monthly_cap_usd_micros: number | null
          allowed_model_tiers: string[]
          cancel_at_period_end: boolean
          current_period_end: string | null
          max_courses: number | null
          plan_id: string
          plan_name: string
          provider_subscription_id: string | null
          source: string
          status: string
        }[]
      }
      mark_announcements_seen: { Args: never; Returns: number }
      match_file_text: {
        Args: {
          p_course?: string
          p_include_superseded?: boolean
          p_limit?: number
          p_model: string
          query_embedding: string
        }
        Returns: {
          bucket: Database["public"]["Enums"]["file_bucket"]
          course_id: string
          file_id: number
          file_name: string
          part_no: number
          similarity: number
          text: string
          text_id: number
          unit_kind: string
          unit_no: number
        }[]
      }
      material_history_record: { Args: { p_run_id: string }; Returns: Json }
      planner_series_check_rows: {
        Args: { p_require_id: boolean; p_rows: Json }
        Returns: undefined
      }
      planner_series_create: {
        Args: { p_freq: string; p_rows: Json; p_until: string }
        Returns: string
      }
      planner_series_delete: {
        Args: { p_from: string; p_scope: string; p_series_id: string }
        Returns: number
      }
      planner_series_max_occurrences: { Args: never; Returns: number }
      planner_series_update: {
        Args: {
          p_from: string
          p_rows: Json
          p_scope: string
          p_series_id: string
        }
        Returns: number
      }
      raise_attention: {
        Args: {
          p_course_id: string
          p_entity: string
          p_field: string
          p_from: Json
          p_kind: string
          p_question: string
          p_ref: string
          p_suggested: Json
          p_sync_run_id: number
          p_to: Json
        }
        Returns: boolean
      }
      reading_match_tokens: { Args: { p_text: string }; Returns: string[] }
      run_transform: {
        Args: { p_run_id: string; p_trigger?: string }
        Returns: number
      }
      search_file_text: {
        Args: {
          p_course?: string
          p_include_superseded?: boolean
          p_limit?: number
          q: string
        }
        Returns: {
          bucket: Database["public"]["Enums"]["file_bucket"]
          course_id: string
          file_id: number
          file_name: string
          rank: number
          snippet: string
          text_id: number
          unit_kind: string
          unit_no: number
        }[]
      }
      stage_announcements: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      stage_assignments: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      stage_attempts: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      stage_content: { Args: { p_run_id: string }; Returns: Json }
      stage_courses: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      stage_files: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      stage_gaps: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      stage_gradebook: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      strip_ai_policy: { Args: { p_text: string }; Returns: string }
      suggested_start: {
        Args: { p_course_id: string; p_due: string; p_effort: number }
        Returns: string
      }
      supersede_replaced_files: {
        Args: { p_run_id: string; p_sync_run_id: number }
        Returns: Json
      }
      sync_change_lines: { Args: { p_stages: Json }; Returns: Json }
      sync_claim: { Args: { p_id: number }; Returns: boolean }
      sync_close: {
        Args: { p_id: number; p_report: Json; p_state: string }
        Returns: undefined
      }
      sync_enqueue: { Args: { p_trigger: string }; Returns: number }
      sync_file_outside_link: {
        Args: { p_id: number; p_url: string }
        Returns: boolean
      }
      sync_file_pull_outcomes: { Args: { p_failed: Json }; Returns: Json }
      sync_file_stored: {
        Args: {
          p_bytes: number
          p_id: number
          p_key: string
          p_mime: string
          p_relpath: string
          p_sha256: string
          p_text_status: string
        }
        Returns: boolean
      }
      sync_file_text_put: {
        Args: { p_file_id: number; p_units: Json }
        Returns: {
          inserted: number
          present: number
        }[]
      }
      sync_file_worklist: {
        Args: never
        Returns: {
          attempt_id: string
          bucket: string
          file_name: string
          id: number
          mime: string
          relpath: string
          source_url: string
        }[]
      }
      sync_login_ok: { Args: never; Returns: number }
      sync_login_required: { Args: never; Returns: number }
      sync_login_sync_due: { Args: { p_now: string }; Returns: boolean }
      sync_next: {
        Args: never
        Returns: {
          created_at: string
          id: number
          params: Json
        }[]
      }
      sync_own_claims: {
        Args: never
        Returns: {
          claim_attempts: number
          claimed_at: string
          id: number
          run_id: string
        }[]
      }
      sync_register_run: {
        Args: { p_id: number; p_run_id: string }
        Returns: boolean
      }
      sync_request_announcement_review: {
        Args: { p_after: number }
        Returns: number
      }
      sync_request_inbox_apply: { Args: { p_after: number }; Returns: number }
      sync_requeue_orphans: { Args: never; Returns: number }
      sync_run_outcome: {
        Args: { p_run_id: string }
        Returns: {
          status: string
          summary: Json
          sync_run_id: number
        }[]
      }
      sync_sweep_stale: { Args: never; Returns: number }
      transform_tick: { Args: never; Returns: Json }
      workspace_ask: {
        Args: { p_conversation_id: string; p_text: string }
        Returns: Json
      }
      workspace_ask_with: {
        Args: { p_conversation_id: string; p_options: Json; p_text: string }
        Returns: Json
      }
      workspace_attachment_read: {
        Args: { p_id: number; p_kind: string; p_max_chars: number }
        Returns: Json
      }
      workspace_begin: {
        Args: {
          p_model: string
          p_provider: string
          p_request_id: number
          p_tier: string
        }
        Returns: string
      }
      workspace_cancel: { Args: { p_request_id: number }; Returns: boolean }
      workspace_claim: {
        Args: { p_runner: string }
        Returns: {
          claude_session_id: string
          conversation_id: string
          history: Json
          prior_tier: string
          prompt: string
          request_id: number
          user_message_id: string
        }[]
      }
      workspace_claim_v2: {
        Args: { p_runner: string }
        Returns: {
          conversation_id: string
          prompt: string
          request_id: number
          user_message_id: string
        }[]
      }
      workspace_claim_v3: {
        Args: { p_max_open?: number; p_runner: string }
        Returns: {
          conversation_id: string
          prompt: string
          request_id: number
          user_message_id: string
        }[]
      }
      workspace_document_delete: {
        Args: { p_document_id: number; p_object_removed: boolean }
        Returns: Json
      }
      workspace_finish: {
        Args: {
          p_claude_session_id: string
          p_content: string
          p_cost_usd: number
          p_duration_ms: number
          p_error_code: string
          p_model: string
          p_request_id: number
          p_state: string
          p_tool_calls: Json
        }
        Returns: undefined
      }
      workspace_heartbeat: { Args: { p_runner: string }; Returns: undefined }
      workspace_ingest_claim: { Args: { p_runner: string }; Returns: Json }
      workspace_ingest_finish: {
        Args: {
          p_document_id: number
          p_error_code: string
          p_outcome: string
          p_runner: string
        }
        Returns: string
      }
      workspace_ingest_heartbeat: {
        Args: { p_runner: string }
        Returns: undefined
      }
      workspace_ingest_put_text: {
        Args: { p_document_id: number; p_runner: string; p_units: Json }
        Returns: number
      }
      workspace_job_claim: {
        Args: { p_kinds: string[]; p_runner: string }
        Returns: Json
      }
      workspace_job_finish: {
        Args: {
          p_conversation_id: string
          p_kind: string
          p_outcome: string
          p_runner: string
          p_summary: string
          p_through: string
        }
        Returns: Json
      }
      workspace_planner_feed: {
        Args: {
          p_from: string
          p_request_id: number
          p_runner: string
          p_to: string
        }
        Returns: Json
      }
      workspace_prompt_max: { Args: never; Returns: number }
      workspace_proposal_decide: {
        Args: { p_decision: string; p_id: number; p_value?: Json }
        Returns: {
          applied: boolean
          state: string
        }[]
      }
      workspace_proposal_value_check: {
        Args: { p_field: string; p_target: string; p_value: Json }
        Returns: Json
      }
      workspace_proposals_expire: { Args: never; Returns: number }
      workspace_propose: {
        Args: {
          p_field: string
          p_reason: string
          p_request_id: number
          p_row_id: string
          p_runner: string
          p_target: string
          p_value: Json
        }
        Returns: {
          label: string
          new_value: Json
          old_value: Json
          proposal_id: number
        }[]
      }
      workspace_search: {
        Args: {
          p_courses?: string[]
          p_kinds?: string[]
          p_limit?: number
          p_min_similarity?: number
          p_model?: string
          p_q: string
          p_query_embedding: string
        }
        Returns: {
          course_id: string
          document_id: number
          file_id: number
          has_notes: boolean
          kind: string
          part_no: number
          passage: string
          score: number
          similarity: number
          title: string
          unit_id: number
          unit_kind: string
          unit_no: number
          written_at: string
        }[]
      }
      workspace_search_timing: { Args: never; Returns: number[] }
      workspace_stream: {
        Args: { p_delta: string; p_request_id: number; p_seq: number }
        Returns: boolean
      }
      workspace_turn_context: {
        Args: { p_request_id: number; p_runner: string }
        Returns: Json
      }
      workspace_turn_put: {
        Args: {
          p_facts: Json
          p_request_id: number
          p_runner: string
          p_sources: Json
        }
        Returns: number
      }
      workspace_upload_register: {
        Args: {
          p_byte_size: number
          p_course_id?: string
          p_mime: string
          p_sha256: string
          p_signed_url: string
          p_signed_url_expires_at: string
          p_title: string
        }
        Returns: Json
      }
      workspace_upload_retry: {
        Args: {
          p_document_id: number
          p_signed_url: string
          p_signed_url_expires_at: string
        }
        Returns: Json
      }
    }
    Enums: {
      aggregation_rule:
        | "sum"
        | "average"
        | "average_drop_lowest"
        | "rank_weighted"
        | "normalized"
        | "single"
        | "manual"
        | "unknown"
      assignment_type:
        | "exam"
        | "final_exam"
        | "quiz"
        | "lab"
        | "homework"
        | "reading"
        | "presentation"
        | "group_presentation"
        | "project"
        | "paper"
        | "discussion_post"
        | "form"
        | "checkpoint"
        | "meeting"
        | "evaluation"
        | "activity"
        | "attendance"
        | "participation"
        | "other"
      classifier: "rule" | "agent" | "stack" | "blackboard"
      confidence_level: "confirmed" | "tentative" | "inferred"
      course_kind:
        | "lecture"
        | "recitation"
        | "lab"
        | "seminar"
        | "internship"
        | "online"
      data_source:
        | "syllabus"
        | "course_deck"
        | "blackboard"
        | "ical"
        | "manual"
        | "inferred"
      file_bucket:
        | "syllabus_policy"
        | "schedule"
        | "lecture_slides"
        | "readings"
        | "assignment_spec"
        | "lab_materials"
        | "project_materials"
        | "my_submissions"
        | "admin"
        | "media_links"
        | "unclassified"
      grading_method: "weighted_pct" | "points" | "qualitative" | "unknown"
      planner_event_kind:
        | "event"
        | "task"
        | "out_of_office"
        | "focus_time"
        | "working_location"
        | "appointment_slot"
      priority_level: "low" | "normal" | "high" | "critical"
      progress_status:
        | "not_started"
        | "planned"
        | "in_progress"
        | "submitted"
        | "graded"
        | "missed"
        | "excused"
        | "not_applicable"
        | "waived"
      recurrence_kind: "one_off" | "recurring"
      session_kind:
        | "lecture"
        | "exam"
        | "lab"
        | "presentation"
        | "practice"
        | "guest"
        | "no_class"
        | "discussion"
        | "other"
      staff_role:
        | "instructor"
        | "ta"
        | "coordinator"
        | "faculty_sponsor"
        | "site_supervisor"
        | "guest"
      submission_channel:
        | "blackboard"
        | "in_class"
        | "email"
        | "external_site"
        | "discussion_board"
        | "none"
        | "unknown"
      syllabus_status: "complete" | "partial" | "missing"
      text_status: "pending" | "extracted" | "failed" | "na"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends (DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never) = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends (PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never) = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {
      aggregation_rule: [
        "sum",
        "average",
        "average_drop_lowest",
        "rank_weighted",
        "normalized",
        "single",
        "manual",
        "unknown",
      ],
      assignment_type: [
        "exam",
        "final_exam",
        "quiz",
        "lab",
        "homework",
        "reading",
        "presentation",
        "group_presentation",
        "project",
        "paper",
        "discussion_post",
        "form",
        "checkpoint",
        "meeting",
        "evaluation",
        "activity",
        "attendance",
        "participation",
        "other",
      ],
      classifier: ["rule", "agent", "stack", "blackboard"],
      confidence_level: ["confirmed", "tentative", "inferred"],
      course_kind: [
        "lecture",
        "recitation",
        "lab",
        "seminar",
        "internship",
        "online",
      ],
      data_source: [
        "syllabus",
        "course_deck",
        "blackboard",
        "ical",
        "manual",
        "inferred",
      ],
      file_bucket: [
        "syllabus_policy",
        "schedule",
        "lecture_slides",
        "readings",
        "assignment_spec",
        "lab_materials",
        "project_materials",
        "my_submissions",
        "admin",
        "media_links",
        "unclassified",
      ],
      grading_method: ["weighted_pct", "points", "qualitative", "unknown"],
      planner_event_kind: [
        "event",
        "task",
        "out_of_office",
        "focus_time",
        "working_location",
        "appointment_slot",
      ],
      priority_level: ["low", "normal", "high", "critical"],
      progress_status: [
        "not_started",
        "planned",
        "in_progress",
        "submitted",
        "graded",
        "missed",
        "excused",
        "not_applicable",
        "waived",
      ],
      recurrence_kind: ["one_off", "recurring"],
      session_kind: [
        "lecture",
        "exam",
        "lab",
        "presentation",
        "practice",
        "guest",
        "no_class",
        "discussion",
        "other",
      ],
      staff_role: [
        "instructor",
        "ta",
        "coordinator",
        "faculty_sponsor",
        "site_supervisor",
        "guest",
      ],
      submission_channel: [
        "blackboard",
        "in_class",
        "email",
        "external_site",
        "discussion_board",
        "none",
        "unknown",
      ],
      syllabus_status: ["complete", "partial", "missing"],
      text_status: ["pending", "extracted", "failed", "na"],
    },
  },
} as const
