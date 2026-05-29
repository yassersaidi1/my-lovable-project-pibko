-- Categories table
CREATE TABLE public.categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,
  label_ar text NOT NULL,
  label_fr text NOT NULL,
  label_en text NOT NULL,
  description_ar text,
  description_fr text,
  description_en text,
  icon text NOT NULL DEFAULT 'Sparkles',
  sort_order integer NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid
);

ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;

CREATE POLICY "public reads active categories"
  ON public.categories FOR SELECT
  USING (is_active = true OR has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE POLICY "admins manage categories"
  ON public.categories FOR ALL
  USING (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'))
  WITH CHECK (has_role(auth.uid(),'super_admin') OR has_role(auth.uid(),'admin'));

CREATE TRIGGER trg_categories_updated_at
  BEFORE UPDATE ON public.categories
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Link products to category
ALTER TABLE public.products
  ADD COLUMN category_id uuid REFERENCES public.categories(id) ON DELETE SET NULL;

CREATE INDEX idx_products_category_id ON public.products(category_id);

-- Seed AI categories
INSERT INTO public.categories (slug, label_ar, label_fr, label_en, description_ar, description_fr, description_en, icon, sort_order)
VALUES
  ('ai-prompts', 'برومبتات وقوالب AI', 'Prompts & Modèles IA', 'AI Prompts & Templates',
   'مكتبة برومبتات جاهزة للكتابة والتسويق والبرمجة',
   'Bibliothèque de prompts prêts pour le marketing, la rédaction et le code',
   'Ready-to-use prompts for writing, marketing and code',
   'MessageSquare', 1),
  ('ai-models', 'نماذج AI ومُحسَّنة', 'Modèles & Fine-tunes IA', 'AI Models & Fine-tunes',
   'نماذج ذكاء اصطناعي ومُحسَّنة لاستخدامات متخصصة',
   'Modèles IA et fine-tunes pour usages spécialisés',
   'Custom AI models and fine-tunes for specific use cases',
   'Cpu', 2),
  ('ai-api-tools', 'أدوات AI عبر API', 'Outils IA via API', 'AI API Tools',
   'تكاملات وأدوات جاهزة عبر API للمطورين',
   'Intégrations et outils via API pour développeurs',
   'API-ready integrations and tools for developers',
   'Plug', 3),
  ('ai-packs', 'باقات اشتراك AI', 'Packs d''abonnement IA', 'AI Subscription Packs',
   'باقات اشتراك في خدمات الذكاء الاصطناعي الشهيرة',
   'Abonnements aux services IA populaires',
   'Subscriptions to popular AI services',
   'Package', 4);