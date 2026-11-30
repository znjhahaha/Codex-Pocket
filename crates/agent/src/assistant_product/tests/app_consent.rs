use super::*;

#[tokio::test]
async fn rc84_native_app_consent_reaches_product_and_phone_answer_is_written_once() {
    for approved in [true, false] {
        let mut f=Fixture::new(false).await;
        let snapshot=f.send("view-browser").await;
        let op=Fixture::op(&snapshot,"Coordinator");
        let mapping=Fixture::mapping(&op);
        // Shape captured from the installed CUA helper. It has no turnId.
        f.io.emit(json!(0),"mcpServer/elicitation/request",&mapping,json!({
            "turnId":null,"serverName":"cua_repl","environmentId":"local","mode":"form",
            "message":"Allow Codex to use Google Chrome?",
            "requestedSchema":{"type":"object","properties":{}},
            "_meta":{"codex_approval_kind":"mcp_tool_call","connector_id":"computer-use",
                "connector_name":"Computer Use","persist":["session","always"],
                "tool_params":{"app":"chrome.exe"},
                "tool_params_display":[{"display_name":"App","name":"app","value":"Google Chrome"}]}
        }));
        let waiting=f.read().await;
        let current=waiting["operations"].as_array().unwrap().iter().find(|v|v["id"]==op["id"]).unwrap();
        assert_eq!(current["phase"],"Waiting");
        assert_eq!(current["question"]["kind"],"Approval");
        assert!(current["question"]["text"].as_str().unwrap().contains("Google Chrome"));
        let answer=json!({"operationId":op["id"],"requestId":current["question"]["request_id"],
            "response":{"Approval":{"approved":approved}}});
        f.call("assistant/respond",answer.clone(),"phone-consent",false).await.unwrap();
        f.call("assistant/respond",answer,"phone-consent",false).await.unwrap();
        assert_eq!(f.io.answers().len(),1);
        assert_eq!(f.io.answers()[0].1,if approved {json!({"action":"accept","content":{}})}else{json!({"action":"decline"})});
        assert_eq!(f.io.count("turn/start"),1);
        f.stop().await;
    }
}
