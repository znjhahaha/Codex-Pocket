#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod commands;
mod background_recovery;
mod installed_integrations;
mod operation_failures;
#[cfg(test)]
#[path = "../../runtime/test_support/mod.rs"]
mod test_support;
mod deployment;
mod firewall;
mod power;
#[cfg(target_os = "macos")]
mod macos;
use tauri::{Manager,Emitter,menu::{Menu,MenuItem},tray::{TrayIconBuilder,TrayIconEvent,MouseButton,MouseButtonState}};
fn show(app:&tauri::AppHandle){
    if let Some(context)=app.try_state::<commands::Context>(){
        let context=context.inner().clone();
        // Manifest/executable verification and spawning must not block window input.
        tauri::async_runtime::spawn_blocking(move||commands::manual_open(&context));
    }
    if let Some(w)=app.get_webview_window("main"){let _=w.show();let _=w.unminimize();let _=w.set_focus();}
}
fn main(){
    tauri::Builder::default()
      .plugin(tauri_plugin_single_instance::init(|app,args,_|{if !args.iter().any(|a|a=="--background"){show(app)}}))
      .setup(|app|{
        let args:Vec<_>=std::env::args_os().collect();
        #[cfg(target_os = "macos")]
        let preparation = pocket_desktop_runtime::macos::prepare();
        #[cfg(target_os = "macos")]
        {
            app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            macos::start_updater();
        }
        let root=pocket_desktop_runtime::storage::install_root()?;
        let explicit=args.iter().position(|a|a=="--state").and_then(|i|args.get(i+1)).map(std::path::PathBuf::from);
        #[cfg(target_os = "macos")]
        if pocket_desktop_runtime::macos::is_preview() {
            if explicit.as_ref().is_some_and(|s| *s != root.join("agent")) {
                return Err("macos_preview_state_changed".into());
            }
            // A preview must never start helpers from a prior install if its own seal failed.
            preparation.as_ref().map_err(|e| format!("Preview startup failed: {e:#}"))?;
        }
        // An invalid official installation can still open its diagnostic UI.
        #[cfg(target_os = "macos")]
        let prepared=preparation.as_ref().ok().cloned();
        #[cfg(not(target_os = "macos"))]
        let prepared=None;
        let installed=prepared.or_else(||pocket_desktop_runtime::launcher::resolve_release(&root).ok());
        let state=explicit.or_else(||installed.as_ref().map(|(_,s)|s.clone())).unwrap_or(root.join("agent"));
        pocket_desktop_runtime::storage::plain(&state)?;
        let bin=installed.map(|(b,_)|b).unwrap_or(std::env::current_exe()?.parent().unwrap().to_owned());
        let config=app.config().app.windows.first().unwrap();
        tauri::WebviewWindowBuilder::from_config(app,config)?.on_navigation(|url| {
            url.scheme()=="tauri"&&url.host_str()==Some("localhost") || url.scheme()=="http"&&url.host_str()==Some("tauri.localhost") || cfg!(debug_assertions)&&url.scheme()=="http"&&url.host_str()==Some("localhost")&&url.port()==Some(1420)
        }).build()?;
        #[cfg(windows)] if let Some(window)=app.get_webview_window("main"){
            use tauri::window::{Effect,EffectsBuilder};
            // Optional composition: Windows can disable effects for accessibility.
            let _=window.set_effects(EffectsBuilder::new().effect(Effect::Acrylic).color((27,43,37,130).into()).build());
        }
        let context=commands::Context::new(state,bin);
        #[cfg(target_os = "macos")]
        {
            if let Err(error) = preparation {
                *context.preparation_error.lock().unwrap() = Some(commands::fail("installation", error));
            } else if args.iter().any(|a| a == "--background") {
                let context = context.clone();
                tauri::async_runtime::spawn_blocking(move || commands::manual_open(&context));
            }
        }
        app.manage(context.clone());
        let open=MenuItem::with_id(app,"open","打开 Codex Pocket",true,None::<&str>)?;
        let codex=MenuItem::with_id(app,"codex","打开 Codex",true,None::<&str>)?;
        let quit=MenuItem::with_id(app,"quit","退出界面 · 保持远程连接",true,None::<&str>)?;
        let pair=MenuItem::with_id(app,"pair","配对手机",true,None::<&str>)?;
        let pause=MenuItem::with_id(app,"pause","暂停远程连接…",true,None::<&str>)?;
        let menu=Menu::with_items(app,&[&open,&codex,&pair,&pause,&quit])?;
        // Shared with the menu: the same entry pauses a running connection and brings a paused one back.
        let remote_enabled=std::sync::Arc::new(std::sync::atomic::AtomicBool::new(true));
        let remote_for_menu=remote_enabled.clone();
        let tray=TrayIconBuilder::with_id("pocket-status").icon(app.default_window_icon().unwrap().clone()).tooltip("Codex Pocket · 正在读取状态").menu(&menu).show_menu_on_left_click(false)
          .on_menu_event(move|app,event|match event.id.as_ref(){"open"=>show(app),"quit"=>app.exit(0),
              "pause"=>{show(app);let _=app.emit("pocket-action",if remote_for_menu.load(std::sync::atomic::Ordering::Relaxed){"pause"}else{"resume"});},
              "pair"|"codex"=>{show(app);let _=app.emit("pocket-action",event.id.as_ref());},_=>{}})
          // One click opens the window, the way a tray icon is expected to; a double click arrives as two and changes nothing.
          .on_tray_icon_event(|tray,event|if matches!(event,TrayIconEvent::Click{button:MouseButton::Left,button_state:MouseButtonState::Up,..}|TrayIconEvent::DoubleClick{button:MouseButton::Left,..}){show(tray.app_handle())}).build(app)?;
        let application=app.handle().clone();
        std::thread::spawn(move||{let mut remote=true;let mut awake=false;loop{
            let state=commands::tray_state(&context);
            let _=tray.set_tooltip(Some(&state.tooltip));
            // The menu's own words follow what it would do: pause while connected, resume while paused.
            if state.remote_enabled!=remote{remote=state.remote_enabled;remote_enabled.store(remote,std::sync::atomic::Ordering::Relaxed);let _=pause.set_text(if remote{"暂停远程连接…"}else{"恢复远程连接"});}
            // This thread owns the power request, so it is the one that makes it and gives it back.
            if state.keep_awake!=awake&&power::hold(state.keep_awake){awake=state.keep_awake;context.keeping_awake.store(awake,std::sync::atomic::Ordering::Relaxed);}
            if let Ok(_guard)=context.operation.try_lock(){
                let visible=application.get_webview_window("main").and_then(|w|w.is_visible().ok()).unwrap_or(false);
                #[cfg(not(target_os = "macos"))]
                if pocket_desktop_runtime::ui_update::request(&root,&context.state,visible).unwrap_or(false){application.exit(0);break}
                #[cfg(target_os = "macos")] let _=visible;
            }
            std::thread::sleep(std::time::Duration::from_secs(5));
        }});
        if !args.iter().any(|a|a=="--background"){show(app.handle());}Ok(())
      })
      .on_window_event(|window,event|if let tauri::WindowEvent::CloseRequested{api,..}=event{api.prevent_close();let _=window.hide();})
      .invoke_handler(tauri::generate_handler![commands::dashboard,commands::check_updates,commands::restart_update,commands::acknowledge_restart_notice,commands::set_automatic_updates,commands::repair_assistant,commands::assistant_storage_read,commands::assistant_storage_clean,commands::teams,commands::team_models,commands::team_stop,commands::team_members,commands::team_unqueue,commands::team_held_forget,commands::team_proposal_decline,commands::agent_history_agents,commands::agent_history_list,commands::agent_history_import,commands::team_template_delete,installed_integrations::repair_installed_integration,commands::request_upgrade,firewall::allow_lan_firewall,commands::set_remote,commands::set_keep_awake,commands::reveal_diagnostics,commands::pair_device,commands::revoke_device,commands::check_startup,commands::set_startup,commands::open_login_settings,commands::export_diagnostics,commands::configure_routes,commands::configure_relay,commands::detect_lan,commands::session_preferences_update,commands::open_codex,commands::configure_connectivity,commands::cloudflare_accounts,commands::cloudflare_zones,commands::setup_fixed,deployment::activate_relay,deployment::inspect_ssh,deployment::preflight_ssh,deployment::deploy_relay,deployment::rollback_relay,deployment::export_relay,deployment::rollback_cloudflare])
      .run(tauri::generate_context!()).expect("Could not start Codex Pocket");
}
