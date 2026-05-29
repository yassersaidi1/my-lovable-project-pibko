
CREATE TABLE public.cm_shifts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  cm_id uuid NOT NULL,
  start_time timestamptz NOT NULL DEFAULT now(),
  end_time timestamptz,
  duration_minutes integer,
  status text NOT NULL DEFAULT 'in_progress',
  start_notes text,
  end_notes text,
  ip_address text,
  performance_tags text[] DEFAULT '{}'::text[],
  admin_note text,
  updated_by_admin uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT cm_shifts_status_check CHECK (status IN ('in_progress','completed','forced'))
);

CREATE INDEX cm_shifts_cm_start_idx ON public.cm_shifts (cm_id, start_time DESC);
CREATE UNIQUE INDEX cm_shifts_one_open_idx ON public.cm_shifts (cm_id) WHERE status = 'in_progress';

ALTER TABLE public.cm_shifts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "cm view own shifts"
  ON public.cm_shifts FOR SELECT
  USING (cm_id = auth.uid()
    OR has_role(auth.uid(),'super_admin')
    OR has_role(auth.uid(),'admin'));

CREATE POLICY "cm insert own shift"
  ON public.cm_shifts FOR INSERT
  WITH CHECK (cm_id = auth.uid() AND has_role(auth.uid(),'community_manager'));

CREATE POLICY "cm update own open shift"
  ON public.cm_shifts FOR UPDATE
  USING (cm_id = auth.uid() AND status = 'in_progress')
  WITH CHECK (cm_id = auth.uid());

CREATE POLICY "admins manage shifts"
  ON public.cm_shifts FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE TRIGGER cm_shifts_set_updated_at
  BEFORE UPDATE ON public.cm_shifts
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- shift tasks linkage
CREATE TABLE public.cm_shift_tasks (
  shift_id uuid NOT NULL REFERENCES public.cm_shifts(id) ON DELETE CASCADE,
  task_id uuid NOT NULL REFERENCES public.tasks(id) ON DELETE CASCADE,
  was_completed boolean NOT NULL DEFAULT false,
  comments text,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (shift_id, task_id)
);

ALTER TABLE public.cm_shift_tasks ENABLE ROW LEVEL SECURITY;

CREATE POLICY "shift tasks select"
  ON public.cm_shift_tasks FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.cm_shifts s WHERE s.id = shift_id
    AND (s.cm_id = auth.uid() OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))));

CREATE POLICY "shift tasks cm manage"
  ON public.cm_shift_tasks FOR ALL
  USING (EXISTS (SELECT 1 FROM public.cm_shifts s WHERE s.id = shift_id AND s.cm_id = auth.uid()))
  WITH CHECK (EXISTS (SELECT 1 FROM public.cm_shifts s WHERE s.id = shift_id AND s.cm_id = auth.uid()));

CREATE POLICY "shift tasks admin manage"
  ON public.cm_shift_tasks FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

-- RPC: end an open shift atomically
CREATE OR REPLACE FUNCTION public.end_cm_shift(_shift_id uuid, _end_notes text DEFAULT NULL)
RETURNS public.cm_shifts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.cm_shifts;
BEGIN
  SELECT * INTO v_row FROM public.cm_shifts WHERE id = _shift_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'shift_not_found'; END IF;
  IF v_row.cm_id <> auth.uid()
     AND NOT has_role(auth.uid(),'super_admin')
     AND NOT has_role(auth.uid(),'admin') THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  IF v_row.status <> 'in_progress' THEN
    RAISE EXCEPTION 'shift_not_open';
  END IF;
  UPDATE public.cm_shifts
    SET end_time = now(),
        duration_minutes = GREATEST(0, EXTRACT(EPOCH FROM (now() - start_time))::int / 60),
        status = 'completed',
        end_notes = COALESCE(_end_notes, end_notes)
    WHERE id = _shift_id
    RETURNING * INTO v_row;
  RETURN v_row;
END;
$$;

-- RPC: admin force-close a shift
CREATE OR REPLACE FUNCTION public.admin_force_close_shift(_shift_id uuid, _end_time timestamptz DEFAULT NULL, _admin_note text DEFAULT NULL)
RETURNS public.cm_shifts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.cm_shifts;
  v_end timestamptz;
BEGIN
  IF NOT (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin')) THEN
    RAISE EXCEPTION 'forbidden';
  END IF;
  SELECT * INTO v_row FROM public.cm_shifts WHERE id = _shift_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'shift_not_found'; END IF;
  v_end := COALESCE(_end_time, now());
  UPDATE public.cm_shifts
    SET end_time = v_end,
        duration_minutes = GREATEST(0, EXTRACT(EPOCH FROM (v_end - start_time))::int / 60),
        status = 'forced',
        admin_note = COALESCE(_admin_note, admin_note),
        updated_by_admin = auth.uid()
    WHERE id = _shift_id
    RETURNING * INTO v_row;
  RETURN v_row;
END;
$$;
