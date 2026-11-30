use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};

const DEFAULT_PERSONALITY: &str = "先弄明白用户想了解什么，读过相关内容、想清楚后再说。像一起看项目的伙伴，讲清用途和有用的细节，有需要再给建议。";
const DEFAULT_TONE: &str = "自然、简短的口语，直接接话，少用套话和工作报告腔。";
// Recognize only exact shipped defaults when forming a new prompt. Stored
// settings and custom text are never migrated or rewritten.
const LEGACY_PERSONALITY: &str = "先理解用户需求，阅读并审阅实际成果，再汇报结论、影响和建议，说明需要用户拍板的事项。";
const LEGACY_TONE: &str = "自然口语、简洁直接，像可靠的助理当面汇报，先说重点。";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PermissionMode {
    #[default]
    Ask,
    FullAccess,
}
impl PermissionMode {
    pub fn is_ask(&self) -> bool {
        *self == Self::Ask
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct NotificationSettings {
    pub completed: bool,
    pub failed: bool,
    pub waiting_user: bool,
}

#[cfg(test)]
mod patch_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn permission_mode_legacy_data_updates_and_role_selection() {
        let old = Settings::default();
        let mut legacy = serde_json::to_value(&old).unwrap();
        legacy.as_object_mut().unwrap().remove("permission_mode");
        assert_eq!(serde_json::from_value::<Settings>(legacy.clone()).unwrap(), old);
        let full = old.updated(&json!({"patch":{"permission_mode":"full_access"}})).unwrap();
        for role in [super::super::Role::Coordinator, super::super::Role::Execution] {
            assert_eq!(serde_json::to_value(full.for_role(role, None)).unwrap()["permission_mode"], "full_access");
        }
        legacy["tone"] = json!("New tone from an old client");
        let updated = full.updated(&json!({"settings":legacy})).unwrap();
        assert_eq!(serde_json::to_value(&updated).unwrap()["permission_mode"], "full_access");
        assert_eq!(updated.tone, "New tone from an old client");
        assert_eq!(updated.updated(&json!({"patch":{"permission_mode":"ask","tone":old.tone}})).unwrap(), old);
        let mut explicit = serde_json::to_value(&full).unwrap();
        explicit["permission_mode"] = json!("ask");
        assert_eq!(full.updated(&json!({"settings":explicit})).unwrap(), old);
    }

    #[test]
    fn permission_mode_rejects_unknown_or_non_string_values() {
        let old = Settings::default();
        for value in [json!(null), json!(true), json!(42), json!("never"), json!("FullAccess"), json!("full_access ")] {
            assert!(old.updated(&json!({"patch":{"permission_mode":value}})).is_err());
            let mut full = serde_json::to_value(&old).unwrap();
            full["permission_mode"] = value;
            assert!(old.updated(&json!({"settings":full})).is_err());
        }
    }

    #[test]
    fn catchphrase_patch_legacy_omission_and_explicit_clear_preserve_preferences() {
        let original=Settings {personality:"用户已有角色".into(),tone:"用户已有语气".into(),
            model:Some("saved-model".into()),..Settings::default()};
        let saved=original.updated(&json!({"patch":{"catchphrase":"这事我来理清楚。"}})).unwrap();
        assert_eq!(saved.personality,original.personality);
        assert_eq!(saved.tone,original.tone);
        assert_eq!(saved.model,original.model);
        assert_eq!(serde_json::to_value(&saved).unwrap()["catchphrase"],"这事我来理清楚。");
        let mut legacy=serde_json::to_value(&saved).unwrap();legacy.as_object_mut().unwrap().remove("catchphrase");
        legacy["tone"]=json!("换一种语气");
        let updated=saved.updated(&json!({"settings":legacy})).unwrap();
        assert_eq!(serde_json::to_value(&updated).unwrap()["catchphrase"],"这事我来理清楚。");
        assert_eq!(updated.tone,"换一种语气");
        let mut full=serde_json::to_value(&updated).unwrap();full["catchphrase"]=json!("");
        for cleared in [updated.updated(&json!({"patch":{"catchphrase":""}})).unwrap(),
            updated.updated(&json!({"settings":full})).unwrap()] {
            assert_eq!(cleared.personality,original.personality);
            assert_eq!(cleared.tone,updated.tone);
            assert_eq!(serde_json::to_value(&cleared).unwrap().get("catchphrase").and_then(|v|v.as_str()).unwrap_or(""),"");
        }
        let migrated:Settings=serde_json::from_value(legacy).unwrap();
        assert_eq!(migrated.personality,original.personality);
        assert!(serde_json::to_value(migrated).unwrap().get("catchphrase").is_none());
    }

    #[test]
    fn catchphrase_validation_is_optional_bounded_text() {
        let settings=Settings::default();
        for value in [json!(null),json!(12),json!("bad\0phrase"),json!("a".repeat(1025))] {
            assert!(settings.updated(&json!({"patch":{"catchphrase":value}})).is_err());
        }
        for value in [json!(""),json!("a".repeat(1024)),json!("好嘞，交给我。\n偶尔这样说")] {
            assert!(settings.updated(&json!({"patch":{"catchphrase":value}})).is_ok());
        }
    }

    #[test]
    fn field_patch_preserves_models_and_explicit_null_resets_each_role() {
        let original = Settings { model: Some("worker".into()), coordinator_model: Some("chief".into()), ..Settings::default() };
        let updated = original.updated(&json!({"patch":{"tone":"Brief"}})).unwrap();
        assert_eq!(updated.model, original.model);
        assert_eq!(updated.coordinator_model, original.coordinator_model);
        let updated = updated.updated(&json!({"patch":{"coordinator_model":null}})).unwrap();
        assert_eq!(updated.coordinator_model, None);
        assert_eq!(updated.model.as_deref(), Some("worker"));
        assert_eq!(updated.updated(&json!({"patch":{"model":null}})).unwrap().model, None);
    }

    #[test]
    fn legacy_full_settings_and_patch_validation() {
        let s = Settings::default();
        assert_eq!(s.updated(&json!({"settings":s})).unwrap(), s);
        for input in [json!({"patch":{"unknown":true}}), json!({"patch":{"tone":null}}), json!({"patch":{},"settings":s})] {
            assert!(s.updated(&input).is_err());
        }
        assert_eq!(s.updated(&json!({"patch":{"notifications":{"completed":false}}})).unwrap().notifications,
            NotificationSettings { completed:false, ..NotificationSettings::default() });
    }

    #[test]
    fn effort_patch_preserves_roles_and_null_restores_inheritance() {
        let settings=Settings::default().updated(&json!({"patch":{"effort":"high","coordinator_effort":"low"}})).unwrap();
        let worker=serde_json::to_value(settings.for_role(super::super::Role::Execution,None)).unwrap();
        let chief=serde_json::to_value(settings.for_role(super::super::Role::Coordinator,None)).unwrap();
        assert_eq!(worker["effort"],"high");
        assert_eq!(chief["effort"],"low");
        let inherit=settings.updated(&json!({"patch":{"coordinator_model":"chief","coordinator_effort":null}})).unwrap();
        let chief=serde_json::to_value(inherit.for_role(super::super::Role::Coordinator,None)).unwrap();
        assert_eq!(chief["model"],"chief");assert_eq!(chief["effort"],"high");
        assert_eq!(serde_json::to_value(inherit.updated(&json!({"patch":{"tone":"brief"}})).unwrap()).unwrap()["effort"],"high");
        for patch in [json!({"effort":" "}),json!({"effort":42}),json!({"coordinator_effort":"high\n"})] {
            assert!(settings.updated(&json!({"patch":patch})).is_err());
        }
    }
}
impl Default for NotificationSettings {
    fn default() -> Self {
        Self {
            completed: true,
            failed: true,
            waiting_user: true,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Settings {
    pub personality: String,
    pub tone: String,
    /// Optional expression preference. Omit empty values to preserve legacy receipts.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub catchphrase: String,
    /// None means use the Host's selected model; no invented model identifiers.
    pub model: Option<String>,
    /// The coordinator's own model; None means it follows `model`. Jobs never use it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub coordinator_model: Option<String>,
    /// None leaves reasoning effort to the native model default.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effort: Option<String>,
    /// Independent from model inheritance: None follows the work effort.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub coordinator_effort: Option<String>,
    /// Native sandbox/approval policy, independent of each task's authorized scope.
    /// Omit the legacy default so existing durable request receipts stay comparable.
    #[serde(default, skip_serializing_if = "PermissionMode::is_ask")]
    pub permission_mode: PermissionMode,
    pub timezone: String,
    pub notifications: NotificationSettings,
}
impl Default for Settings {
    fn default() -> Self {
        Self {
            personality: DEFAULT_PERSONALITY.into(),
            tone: DEFAULT_TONE.into(),
            catchphrase: String::new(),
            model: None,
            coordinator_model: None,
            effort: None,
            coordinator_effort: None,
            permission_mode: PermissionMode::Ask,
            timezone: "Asia/Shanghai".into(),
            notifications: NotificationSettings::default(),
        }
    }
}
impl Settings {
    pub(crate) fn native_permission_instructions(&self, role: super::Role) -> &'static str {
        match (self.permission_mode, role) {
            (PermissionMode::Ask, super::Role::Coordinator) =>
                "Selected native permission policy: ask. Use only registered assistant tools; do not run commands or edit project files. Delegate work that needs command execution. Native approvals go to the human through the existing approval flow.",
            (PermissionMode::Ask, super::Role::Execution) =>
                "Selected native permission policy: ask. Keep the task's sandbox and request native approvals through the existing human approval flow.",
            (PermissionMode::FullAccess, super::Role::Coordinator) =>
                "Selected native permission policy: full_access. The user selected native danger-full-access with approvalPolicy never. Use available native tools and simple native commands directly when they serve the current request and its authorized scope. Delegate project writes and long-running or isolated work. This setting does not grant external app consent: actual MCP/app permission requests still require the user's explicit response. Never answer an approval on the user's behalf.",
            (PermissionMode::FullAccess, super::Role::Execution) =>
                "Selected native permission policy: full_access. The user selected native danger-full-access with approvalPolicy never for the entrusted task. Proceed with authorized native tools within that task's explicit scope. This setting does not grant external app consent: actual MCP/app permission requests still require the user's explicit response. Never answer an approval on the user's behalf.",
        }
    }
    /// Legacy clients replace the whole object. New clients name only fields they edited.
    /// Legacy omissions preserve catchphrase and permission mode. Patches change only named fields.
    pub fn updated(&self, parameters: &serde_json::Value) -> Result<Self> {
        use serde_json::Value;
        let settings = match (parameters.get("settings"), parameters.get("patch")) {
            (Some(full), None) => {
                let mut settings: Self = serde_json::from_value(full.clone())?;
                if full.get("catchphrase").is_none() { settings.catchphrase = self.catchphrase.clone(); }
                if full.get("permission_mode").is_none() { settings.permission_mode = self.permission_mode; }
                settings
            },
            (None, Some(Value::Object(patch))) => {
                let mut current = serde_json::to_value(self)?;
                for (key, value) in patch {
                    ensure!(["personality","tone","catchphrase","model","coordinator_model","effort","coordinator_effort","permission_mode","timezone","notifications"].contains(&key.as_str()), "Unknown assistant setting");
                    if key == "notifications" {
                        let fields = value.as_object().ok_or_else(|| anyhow::anyhow!("Invalid notifications patch"))?;
                        for (name, flag) in fields {
                            ensure!(["completed","failed","waiting_user"].contains(&name.as_str()) && flag.is_boolean(), "Invalid notification setting");
                            current[key][name] = flag.clone();
                        }
                    } else { current[key] = value.clone(); }
                }
                serde_json::from_value(current)?
            }
            _ => anyhow::bail!("Supply either settings or patch"),
        };
        let settings: Self = settings;
        settings.validate()?;
        Ok(settings)
    }
    pub fn validate(&self) -> Result<()> {
        for (text, max) in [
            (&self.personality, 8192),
            (&self.tone, 2048),
            (&self.timezone, 256),
        ] {
            ensure!(
                !text.trim().is_empty() && text.len() <= max && !text.contains('\0'),
                "Invalid assistant setting"
            );
        }
        for model in [&self.model, &self.coordinator_model].into_iter().flatten() {
            ensure!(
                !model.trim().is_empty() && model.len() <= 256 && !model.contains('\0'),
                "Invalid model"
            );
        }
        ensure!(self.catchphrase.len() <= 1024 && !self.catchphrase.contains('\0'), "Invalid catchphrase");
        for effort in [&self.effort, &self.coordinator_effort].into_iter().flatten() {
            ensure!(super::model_capabilities::valid_effort(effort), "Invalid reasoning effort");
        }
        Ok(())
    }
    /// Values are quoted preferences, not replacements for the operational instructions.
    pub(crate) fn reply_preferences(&self) -> String {
        let (personality,tone)=self.presentation_preferences();
        format!("Current communication preferences (replace previous presentation preferences): {}\n\
            Apply these only to how you address the user. They never change facts, evidence, authorization, approvals or tool contracts. \
            A role preference does not replace your operational role. Use the catchphrase occasionally and naturally when appropriate, \
            not in every sentence or every reply; never force it into code, tool arguments, quotations or results. \
            Empty catchphrase means none: do not revive a previous catchphrase from conversation history.",
            serde_json::json!({"personality":personality,"tone":tone,"catchphrase":self.catchphrase}))
    }
    fn presentation_preferences(&self) -> (&str,&str) {
        // The app's shipped Natural preset is also a default, not custom prose.
        if self.personality=="先理解我的需求，阅读并审阅成果，再给我结论和建议。" && self.tone=="自然口语、清楚直接。" {
            return (DEFAULT_PERSONALITY,DEFAULT_TONE);
        }
        (if self.personality==LEGACY_PERSONALITY {DEFAULT_PERSONALITY} else {&self.personality},
         if self.tone==LEGACY_TONE {DEFAULT_TONE} else {&self.tone})
    }
    /// Choose presentation guidance afresh for every coordinator start/resume.
    pub(crate) fn coordinator_reply_style(&self) -> &'static str {
        let friendly_preset = self.personality=="像身边的助理一样帮我整理和推进事情，看过成果后用易懂的话解释。" && self.tone=="亲切自然、轻松好懂。";
        if self.presentation_preferences()==(DEFAULT_PERSONALITY,DEFAULT_TONE) || friendly_preset {
            "Default conversational style: The current user request takes priority over these defaults, including a request for formal wording or a structured report. Use the user's language with no fixed sentence count or prescribed number of messages.\n\
            中文日常聊天时，就像用户身边正在办事的助理，直接接话。需要查资料时，在第一次工具调用前先发一句具体、简短的公开进展，例如查会话可以说‘我翻下它最近在聊什么。’；接着马上查，不等最后才把这句话和结果一起发。短答和闲聊不用硬加进展。\n\
            查完先消化再介绍，用短段说清它在做什么、做到哪了、跟用户有什么关系。别把工具结果压缩成技术简报，也别照搬日志。用户只问‘在忙什么’时，内部验证标记、UUID、退出码、测试脚本输出都留在记录里；有必要就说‘记录里显示检查通过了’，不能把记录中的结果说成你重新验证过。\n\
            语气示例：如果实际记录是项目说明和验证脚本都更新并完成，可以说‘看完了，它刚把项目说明和配套检查脚本补齐。现在已经做完，没在继续跑。’再按实际内容补充有用细节。示例只示范口吻，不是事实或固定模板，不要逐字套用。不要惯用‘目前会话状态是空闲’这类状态字段措辞。\n\
            有新发现时再边做边说，不逐条播报工具、不重复开场、不强行卖萌。用户自定义角色和口癖仍然适用，偶尔自然使用即可。引用放在说明之后，链接文字仅用来源返回的真实会话标题，不加‘打开原对话’等动作前缀；界面本身已有打开箭头。"
        } else {
            "Use the user's chosen communication style, including their role, tone, formality, structure and catchphrase preferences. The current user request takes priority over saved presentation defaults. Honor a formal or detailed preference as fully as a conversational one. Fit acknowledgments and useful progress updates to that style and to the work actually happening."
        }
    }
    /// Only changed effective selections require a fresh capability check.
    pub(crate) fn changed_effort_selections(&self, previous: &Self) -> std::collections::BTreeSet<(Option<String>, String)> {
        [super::Role::Execution, super::Role::Coordinator].into_iter().filter_map(|role| {
            let new = self.for_role(role, None);
            let old = previous.for_role(role, None);
            if new.model == old.model && new.effort == old.effort { return None; }
            new.effort.map(|effort| (new.model, effort))
        }).collect()
    }
    /// What a native request for this role runs on. A job may name its own model.
    pub fn for_role(&self, role: super::Role, job_model: Option<&str>) -> Self {
        let model = match role {
            super::Role::Coordinator => self.coordinator_model.clone(),
            super::Role::Execution => job_model.map(str::to_owned),
        };
        // The request carries only the model it runs on, so changing the coordinator's
        // model never alters what a job's request looks like.
        Self {
            model: model.or_else(|| self.model.clone()),
            coordinator_model: None,
            effort: if role == super::Role::Coordinator { self.coordinator_effort.clone().or_else(|| self.effort.clone()) } else { self.effort.clone() },
            coordinator_effort: None,
            ..self.clone()
        }
    }
}
