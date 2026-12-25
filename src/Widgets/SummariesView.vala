/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

// The notification summaries the panel makes: whether, with which model, and whether to on battery. The panel may use
// the default agent only after the person agrees here.
public class Widgets.SummariesView : Switchboard.SettingsPage {
    public const string SCHEMA = "io.elementary.panel.notifications";

    private const string AGENT_PREFIX = "agent:"; // as the panel reads it

    // The default agent as `oculus-agent --ask-info` describes it
    private class Agent {
        public string id;
        public string name;
        public string vendor;
        public bool available;
    }

    private const string[] POLICIES = { "auto", "always", "plugged-in", "on-open" };

    private Settings settings;
    private Marble.ModelsClient client = new Marble.ModelsClient ();
    private Gtk.DropDown model_dropdown;
    private Gtk.Label model_note;
    private Gtk.DropDown power_dropdown;
    private Gtk.Label power_note;
    private string[] model_ids = { "" };
    private bool filling = false;
    private Agent? agent = null;

    public SummariesView () {
        Object (
            title: _("Notification Summaries"),
            description: local_description (),
            icon: new ThemedIcon ("com.oculusdesktop.notifications"),
            activatable: true
        );
    }

    private static string local_description () {
        return _("A model on this computer keeps a short summary of what is waiting, ready when you open notifications. Nothing leaves this computer.");
    }

    // The panel owns the settings; an older panel has none
    public static bool supported () {
        var source = SettingsSchemaSource.get_default ();
        var schema = source != null ? source.lookup (SCHEMA, true) : null;
        return schema != null && schema.has_key ("summaries");
    }

    construct {
        settings = new Settings (SCHEMA);
        settings.bind ("summaries", status_switch, "active", DEFAULT);

        model_dropdown = new Gtk.DropDown (new Gtk.StringList ({ _("Automatic") }), null) {
            halign = START
        };
        model_note = note ();
        var model_header = new Granite.HeaderLabel (_("Model")) {
            mnemonic_widget = model_dropdown
        };

        power_dropdown = new Gtk.DropDown (new Gtk.StringList ({
            _("Automatic"), _("Always"), _("Only when plugged in"), _("Only when I open notifications")
        }), null) {
            halign = START
        };
        power_note = note ();
        var power_header = new Granite.HeaderLabel (_("Summarize in the background")) {
            mnemonic_widget = power_dropdown
        };

        var install_link = new Gtk.LinkButton.with_label ("settings://system/ai", _("Install models in AI → Models…")) {
            halign = START,
            margin_top = 12
        };

        var box = new Gtk.Box (VERTICAL, 3);
        box.append (model_header);
        box.append (model_dropdown);
        box.append (model_note);
        box.append (power_header);
        box.append (power_dropdown);
        box.append (power_note);
        box.append (install_link);
        child = box;
        show_end_title_buttons = true;

        model_dropdown.notify["selected"].connect (() => {
            if (filling || model_dropdown.selected >= model_ids.length) {
                return;
            }
            var id = model_ids[model_dropdown.selected];
            if (id.has_prefix (AGENT_PREFIX) && id != settings.get_string ("summary-model")) {
                ask_consent.begin (id);
            } else {
                settings.set_string ("summary-model", id);
            }
        });

        show_policy ();
        power_dropdown.notify["selected"].connect (() => {
            if (power_dropdown.selected < POLICIES.length) {
                settings.set_string ("summary-background", POLICIES[power_dropdown.selected]);
            }
        });
        settings.changed["summary-background"].connect (show_policy);
        settings.changed["summary-model"].connect (() => fill_models.begin ());

        // Models come and go on the AI page: look each time the page is shown
        map.connect (() => fill_models.begin ());
    }

    private static Gtk.Label note () {
        var label = new Gtk.Label ("") {
            wrap = true,
            xalign = 0,
            margin_bottom = 12
        };
        label.add_css_class (Granite.STYLE_CLASS_SMALL_LABEL);
        label.add_css_class (Granite.CssClass.DIM);
        return label;
    }

    private void show_policy () {
        var policy = settings.get_string ("summary-background");
        for (uint i = 0; i < POLICIES.length; i++) {
            if (POLICIES[i] == policy) {
                power_dropdown.selected = i;
            }
        }
        switch (policy) {
            case "always":
                power_note.label = _("On battery too. The graphics card is not used on battery, so a model that needs it runs on the processor.");
                break;
            case "plugged-in":
                power_note.label = _("On battery, the summary is made when you open notifications.");
                break;
            case "on-open":
                power_note.label = _("Nothing runs until you open notifications.");
                break;
            default:
                power_note.label = _("A model on the neural processor always runs. Other models run only when plugged in; on battery the summary is made when you open notifications.");
                break;
        }
    }

    private static string disclosure (Agent agent) {
        return _("%s receives the full text of your waiting notifications, including messages and any codes in them, each time the summary is made. It is asked at most every five minutes, or when you open notifications, and that counts against your %s plan. Without a network connection, a model on this computer is used instead.").printf (agent.vendor, agent.vendor);
    }

    private async void ask_consent (string id) {
        var about = agent;
        if (about == null || id != AGENT_PREFIX + about.id) {
            return;
        }
        var dialog = new Granite.MessageDialog (
            _("Send notifications to %s?").printf (about.vendor),
            disclosure (about),
            new ThemedIcon ("dialog-warning"),
            Gtk.ButtonsType.CANCEL
        ) {
            modal = true,
            transient_for = get_root () as Gtk.Window
        };
        var accept = dialog.add_button (_("Use %s").printf (about.name), Gtk.ResponseType.ACCEPT);
        accept.add_css_class (Granite.CssClass.SUGGESTED);

        var response = (int) Gtk.ResponseType.CANCEL;
        dialog.response.connect ((r) => {
            response = r;
            dialog.destroy ();
            ask_consent.callback ();
        });
        dialog.present ();
        // Enter must not agree to this by accident
        dialog.get_widget_for_response (Gtk.ResponseType.CANCEL).grab_focus ();
        yield;

        if (response == Gtk.ResponseType.ACCEPT) {
            settings.set_string ("summary-model", id);
        } else {
            fill_models.begin (); // back to what it was
        }
    }

    private static async Agent? default_agent () {
        try {
            var program = Environment.get_variable ("NOTIFICATIONS_AGENT_COMMAND") ?? "oculus-agent";
            var child = new Subprocess.newv ({ program, "--ask-info" }, STDOUT_PIPE | STDERR_SILENCE);
            string? output;
            yield child.communicate_utf8_async (null, null, out output, null);
            if (!child.get_successful () || output == null) {
                return null;
            }
            var parser = new Json.Parser ();
            parser.load_from_data (output);
            var info = parser.get_root ().get_object ();
            return new Agent () {
                id = info.get_string_member ("id"),
                name = info.get_string_member ("name"),
                vendor = info.get_string_member ("vendor"),
                available = info.get_boolean_member ("available")
            };
        } catch (Error e) {
            debug ("No agent: %s", e.message);
            return null;
        }
    }

    private async void fill_models () {
        agent = yield default_agent ();
        var chosen = settings.get_string ("summary-model");

        string[] ids = { "" };
        string[] names = { _("Automatic") };
        uint selected = 0;
        var text = "";
        try {
            yield client.is_enabled ();
            var models = yield client.list_local_chat_models ();
            var automatic = yield client.find_summary_model ();
            foreach (unowned var model in models.data) {
                if (model.id == chosen) {
                    selected = ids.length;
                }
                ids += model.id;
                var where = Marble.ModelsClient.describe_device (model.device);
                names += model.device != "" ? "%s, %s".printf (model.name, where) : model.name;
            }
            if (selected == 0) {
                text = _("Automatic prefers a model on the neural processor. It uses %s now.").printf (automatic.name);
            }
        } catch (Marble.ModelsError.NO_MODEL e) {
            text = _("No model is installed yet.");
        } catch (Error e) {
            text = _("The model service is not running.");
        }

        var leaves = false;
        if (agent != null && agent.available) {
            var id = AGENT_PREFIX + agent.id;
            if (chosen == id) {
                selected = ids.length;
                text = disclosure (agent);
                leaves = true;
            }
            ids += id;
            names += _("%s, when online").printf (agent.name);
        }
        if (chosen.has_prefix (AGENT_PREFIX) && !leaves) {
            // The panel sends nothing to an agent other than the one agreed to
            text = _("The agent you chose before is no longer your default agent, or cannot be used. Summaries stay on this computer until you choose again.");
        }

        description = leaves
            ? _("A short summary of what is waiting, ready when you open notifications. While you are online, %s writes it.").printf (agent.name)
            : local_description ();
        show_models (ids, names, selected, text);
    }

    private void show_models (string[] ids, string[] names, uint selected, string text) {
        filling = true;
        model_ids = ids;
        model_dropdown.model = new Gtk.StringList (names);
        model_dropdown.selected = selected;
        model_note.label = text;
        model_note.visible = text != "";
        filling = false;
    }
}
