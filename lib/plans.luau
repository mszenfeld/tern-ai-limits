--!strict
-- Plan labels from the provider account type, never from usage percentages.

local PLANS: { [string]: { [string]: string } } = {
	claude = {
		free = "Free",
		pro = "Pro",
		max = "Max",
		["max-5x"] = "Max (5×)",
		["max-20x"] = "Ultra (20×)",
		ultra = "Ultra (20×)",
		team = "Team",
		enterprise = "Enterprise",
	},
	-- These are the names shown by the Codex status card for App Server planType values.
	codex = {
		free = "Free",
		go = "Go",
		plus = "Plus",
		prolite = "Pro 100",
		pro = "Pro 200",
		promax = "Pro 500",
		team = "Business",
		self_serve_business_prolite = "Business Premium",
		self_serve_business_usage_based = "Business",
		business = "Enterprise",
		ent26 = "Enterprise",
		hc_consumption = "Enterprise",
		law = "Enterprise",
		finserv = "Enterprise",
		enterprise_cbp_automation = "Enterprise (Automation)",
		enterprise_cbp_usage_based = "Enterprise",
		enterprise = "Enterprise",
		edu = "Edu",
		edu_plus = "Edu Plus",
		edu_pro = "Edu Pro",
		sci = "Academic Researchers",
		sci_plus = "Academic Researchers Plus",
	},
	-- agy usage doesn't report the plan; these label a `plan` override.
	antigravity = {
		free = "Free",
		plus = "AI Plus",
		pro = "AI Pro",
		ultra = "AI Ultra",
	},
	-- Labels a `plan` override too: Kimi names the plan only together with
	-- the account's email and phone, which AI Limits doesn't ask for.
	kimi = {
		plus = "Plus",
		pro = "Pro",
		max = "Max",
		ultra = "Ultra",
		andante = "Andante",
		moderato = "Moderato",
		allegretto = "Allegretto",
		allegro = "Allegro",
	},
}

local M = {}

function M.label(vendor: string, value: any): string?
	local catalog = PLANS[vendor]
	return if catalog ~= nil and type(value) == "string" then catalog[value] else nil
end

return M
