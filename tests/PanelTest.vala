/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

// The real panel against stand-in schemas, desktop files, model service and agent command. Every case gets a panel of
// its own over settings at their defaults.

// Answers the three routes the panel asks of the model service, over the unix socket it looks for
class FakeModels : SocketService {
    public string catalog = """{"models":[
        {"id":"tiny","name":"Tiny","kind":"chat","fit":{"placement":"cpu"}},
        {"id":"quick","name":"Quick","kind":"chat","fit":{"placement":"npu"}},
        {"id":"painter","name":"Painter","kind":"image","fit":{"placement":"gpu"}},
        {"id":"absent","name":"Absent","kind":"chat","fit":{"placement":"cpu"}}]}""";
    public string installed = """{"data":[{"id":"tiny"},{"id":"quick"},{"id":"painter"}]}""";

    public override bool incoming (SocketConnection connection, Object? source) {
        answer.begin (connection);
        return true;
    }

    private async void answer (SocketConnection connection) {
        try {
            var input = new DataInputStream (connection.input_stream);
            input.set_newline_type (DataStreamNewlineType.CR_LF);
            var request = yield input.read_line_async ();
            string? line = null;
            do {
                line = yield input.read_line_async ();
            } while (line != null && line != "");
            var path = request.split (" ")[1];
            var body = "{\"enabled\":true}";
            if (path == "/v1/models") {
                body = installed;
            } else if (path == "/oculus/v1/catalog") {
                body = catalog;
            }
            var reply = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                .printf (body.length, body);
            yield connection.output_stream.write_all_async (reply.data, Priority.DEFAULT, null, null);
            yield connection.close_async ();
        } catch (Error e) {
            warning ("fake model service: %s", e.message);
        }
    }
}

delegate bool Condition ();

void wait_until (Condition condition) {
    var timer = new Timer ();
    while (!condition ()) {
        assert_cmpfloat (timer.elapsed (), CompareOperator.LT, 20);
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (2000);
        }
    }
}

// Every widget of a type below (and including) root, in tree order
void collect (Gtk.Widget root, Type type, GenericArray<Gtk.Widget> into) {
    if (root.get_type ().is_a (type)) {
        into.add (root);
    }
    for (var child = root.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, into);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

NotificationsPlug plug;
Gtk.Window window;
Gtk.Stack stack;

unowned Gtk.ListBox app_list () {
    var candidates = all (stack, typeof (Gtk.ListBox));
    foreach (unowned var widget in candidates.data) {
        unowned var list = (Gtk.ListBox) widget;
        if (list.get_row_at_index (0) is Widgets.AppEntry) {
            return list;
        }
    }
    assert_not_reached ();
}

Widgets.AppEntry entry (string app_id) {
    Widgets.AppEntry? found = null;
    var candidates = all (stack, typeof (Widgets.AppEntry));
    foreach (unowned var widget in candidates.data) {
        if (((Widgets.AppEntry) widget).app.app_id == app_id) {
            found = (Widgets.AppEntry) widget;
        }
    }
    assert_nonnull (found);
    return found;
}

T first<T> (Gtk.Widget root) {
    var found = all (root, typeof (T));
    assert_cmpint (found.length, CompareOperator.GT, 0);
    return (T) found[0];
}

string subtitle (Gtk.Widget row) {
    return first<Granite.HeaderLabel> (row).secondary_text;
}

void test_apps () {
    var apps = Backend.NotifyManager.get_default ().apps;
    assert_true (apps.has_key ("test.alpha"));
    assert_true (apps.has_key ("test.zulu"));
    assert_true (apps.has_key ("gala-other"));
    // Only apps that say they send notifications are listed
    assert_false (apps.has_key ("test.quiet"));

    // The choice is stored where the notification server reads it: below its own schema's path
    var app = apps["test.alpha"];
    assert_cmpstr (app.settings.path, CompareOperator.EQ, "/io/elementary/notifications/applications/test.alpha/");
}

void test_list_order_and_search () {
    var list = app_list ();
    var names = new GenericArray<string> ();
    for (int i = 0; list.get_row_at_index (i) != null; i++) {
        names.add (((Widgets.AppEntry) list.get_row_at_index (i)).app.app_id);
    }
    // By name, with "Other Apps" last whatever it is called; the first one is chosen
    assert_cmpstr (names[0], CompareOperator.EQ, "test.alpha");
    assert_cmpstr (names[names.length - 1], CompareOperator.EQ, "gala-other");
    assert_true (list.get_selected_row () == list.get_row_at_index (0));

    var search = first<Gtk.SearchEntry> (stack);
    search.text = "zUlU";
    wait_until (() => !entry ("test.alpha").get_child_visible ());
    assert_true (entry ("test.zulu").get_child_visible ());

    search.text = "";
    wait_until (() => entry ("test.alpha").get_child_visible ());
}

void test_app_choices () {
    var list = app_list ();
    var view = first<Widgets.AppSettingsView> (stack);

    list.select_row (entry ("test.zulu"));
    assert_cmpstr (Backend.NotifyManager.get_default ().selected_app_id, CompareOperator.EQ, "test.zulu");
    assert_cmpstr (view.title, CompareOperator.EQ, "Zulu Mail");

    // The header reads markup: a name with angle brackets is escaped
    list.select_row (entry ("test.alpha"));
    assert_cmpstr (view.title, CompareOperator.EQ, "Alpha <Chat>");
    assert_true ("Alpha &lt;Chat&gt;" in view.description);

    var options = all (view, typeof (Widgets.SettingsOption));
    assert_cmpint (options.length, CompareOperator.EQ, 3);
    var alpha = Backend.NotifyManager.get_default ().apps["test.alpha"].settings;
    var zulu = Backend.NotifyManager.get_default ().apps["test.zulu"].settings;
    assert_cmpstr (subtitle (entry ("test.alpha")), CompareOperator.EQ, "Bubbles, Sounds, Notification Center");

    // Switching an option off saves it for the chosen app only, and the list row follows
    first<Gtk.Switch> (options[0]).active = false;
    assert_false (alpha.get_boolean ("bubbles"));
    assert_true (zulu.get_boolean ("bubbles"));
    wait_until (() => subtitle (entry ("test.alpha")) == "Sounds, Notification Center");
    first<Gtk.Switch> (options[1]).active = false;
    first<Gtk.Switch> (options[2]).active = false;
    wait_until (() => subtitle (entry ("test.alpha")) == "Disabled");

    // After choosing another app, the switches show and change that one
    list.select_row (entry ("test.zulu"));
    assert_true (first<Gtk.Switch> (options[0]).active);
    first<Gtk.Switch> (options[1]).active = false;
    assert_false (zulu.get_boolean ("sounds"));
    assert_false (alpha.get_boolean ("bubbles"));
}

void test_do_not_disturb () {
    var view = first<Widgets.AppSettingsView> (stack);
    var bar = first<Gtk.InfoBar> (view);
    assert_false (bar.revealed);

    Gtk.Switch? dnd = null;
    var candidates = all (first<Widgets.Sidebar> (stack), typeof (Gtk.Grid));
    foreach (unowned var widget in candidates.data) {
        var switches = all (widget, typeof (Gtk.Switch));
        if (switches.length == 2) {
            dnd = (Gtk.Switch) switches[0];
            // The second one is the gaming daemon's
            ((Gtk.Switch) switches[1]).active = true;
        }
    }
    assert_nonnull (dnd);
    assert_true (new Settings ("io.elementary.settings-daemon.gaming").get_boolean ("silence-notifications"));

    dnd.active = true;
    assert_true (NotificationsPlug.notify_settings.get_boolean ("do-not-disturb"));
    wait_until (() => bar.revealed);
}

void test_search_results () {
    MainLoop loop = new MainLoop ();
    Gee.TreeMap<string, string>? results = null;
    plug.search.begin ("sound", (obj, res) => {
        results = plug.search.end (res);
        loop.quit ();
    });
    loop.run ();
    assert_true (results.has_key ("Notifications → Do Not Disturb"));
    assert_true (results.has_key ("Notifications → Notification Summaries"));
}

Widgets.SummariesView open_summaries () {
    // The summaries row is in a list of its own, shown once the model service says AI is on
    Gtk.ListBox? summaries = null;
    var candidates = all (first<Widgets.Sidebar> (stack), typeof (Gtk.ListBox));
    foreach (unowned var widget in candidates.data) {
        if (!(((Gtk.ListBox) widget).get_row_at_index (0) is Widgets.AppEntry)) {
            summaries = (Gtk.ListBox) widget;
        }
    }
    assert_nonnull (summaries);
    wait_until (() => summaries.visible);
    summaries.select_row (summaries.get_row_at_index (0));
    // One selection across the two lists
    assert_null (app_list ().get_selected_row ());

    var view = first<Widgets.SummariesView> (stack);
    wait_until (() => view.get_mapped ());
    return view;
}

string[] items (Gtk.DropDown dropdown) {
    string[] result = {};
    var model = (Gtk.StringList) dropdown.model;
    for (uint i = 0; i < model.get_n_items (); i++) {
        result += model.get_string (i);
    }
    return result;
}

bool has_label (Gtk.Widget root, string part) {
    var candidates = all (root, typeof (Gtk.Label));
    foreach (unowned var widget in candidates.data) {
        if (widget.visible && part in ((Gtk.Label) widget).label) {
            return true;
        }
    }
    return false;
}

void test_summaries () {
    var settings = new Settings (Widgets.SummariesView.SCHEMA);
    var view = open_summaries ();
    var dropdowns = all (view, typeof (Gtk.DropDown));
    var models = (Gtk.DropDown) dropdowns[0];
    var power = (Gtk.DropDown) dropdowns[1];

    // Installed chat models with where each runs, then the default agent; image models are not offered
    wait_until (() => items (models).length == 4);
    var names = items (models);
    assert_cmpstr (names[0], CompareOperator.EQ, "Automatic");
    assert_cmpstr (names[1], CompareOperator.EQ, "Tiny, on the processor");
    assert_cmpstr (names[2], CompareOperator.EQ, "Quick, on the neural processor");
    assert_cmpstr (names[3], CompareOperator.EQ, "Claude, when online");
    assert_true (has_label (view, "It uses Quick now."));

    models.selected = 1;
    assert_cmpstr (settings.get_string ("summary-model"), CompareOperator.EQ, "tiny");

    power.selected = 2;
    assert_cmpstr (settings.get_string ("summary-background"), CompareOperator.EQ, "plugged-in");
    assert_true (has_label (view, "On battery, the summary is made when you open notifications."));
    settings.set_string ("summary-background", "on-open");
    wait_until (() => power.selected == 3);
    assert_true (has_label (view, "Nothing runs until you open notifications."));
    settings.set_string ("summary-background", "always");
    wait_until (() => has_label (view, "On battery too."));
}

Granite.MessageDialog? consent_dialog () {
    var toplevels = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < toplevels.get_n_items (); i++) {
        var dialog = toplevels.get_item (i) as Granite.MessageDialog;
        if (dialog != null && dialog.visible) {
            return dialog;
        }
    }
    return null;
}

void test_agent_needs_consent () {
    var settings = new Settings (Widgets.SummariesView.SCHEMA);
    settings.set_string ("summary-model", "");
    var view = open_summaries ();
    var models = (Gtk.DropDown) all (view, typeof (Gtk.DropDown))[0];
    wait_until (() => models.selected == 0 && items (models).length == 4);

    // Refusing leaves the setting alone and puts the choice back
    models.selected = 3;
    wait_until (() => consent_dialog () != null);
    assert_true ("Anthropic" in consent_dialog ().primary_text);
    consent_dialog ().response (Gtk.ResponseType.CANCEL);
    assert_cmpstr (settings.get_string ("summary-model"), CompareOperator.EQ, "");
    wait_until (() => models.selected == 0);

    models.selected = 3;
    wait_until (() => consent_dialog () != null);
    consent_dialog ().response (Gtk.ResponseType.ACCEPT);
    wait_until (() => settings.get_string ("summary-model") == "agent:claude");
    wait_until (() => "Claude writes it" in view.description);

    // An agent agreed to before that is no longer the default gets nothing, and the page says so
    settings.set_string ("summary-model", "agent:other");
    wait_until (() => has_label (view, "no longer your default agent"));
    assert_true ("Nothing leaves this computer" in view.description);
}

void test_placeholder () {
    plug.shown ();
    assert_true (stack.visible_child is Widgets.MainView);
    var apps = Backend.NotifyManager.get_default ().apps;
    var saved = new Gee.HashMap<string, Backend.App> ();
    saved.set_all (apps);
    apps.clear ();
    plug.shown ();
    assert_false (stack.visible_child is Widgets.MainView);
    apps.set_all (saved);
}

void reset (Settings settings) {
    foreach (unowned var key in settings.settings_schema.list_keys ()) {
        settings.reset (key);
    }
}

// A new panel in a window, over settings and a list of apps as they started
class PanelCase {
    private TestFunc body;

    public PanelCase (owned TestFunc body) {
        this.body = (owned) body;
    }

    public void set_up (void* fixture) {
        foreach (unowned var id in new string[] { "io.elementary.notifications", "io.elementary.panel.notifications",
                                                 "io.elementary.settings-daemon.gaming" }) {
            reset (new Settings (id));
        }
        Backend.NotifyManager.instance = null;
        foreach (var app in Backend.NotifyManager.get_default ().apps.values) {
            reset (app.settings);
        }

        plug = new NotificationsPlug ();
        stack = (Gtk.Stack) plug.get_widget ();
        assert_true (plug.get_widget () == stack);
        window = new Gtk.Window () {
            child = stack,
            default_width = 900,
            default_height = 700
        };
        // As on a first start, when the summaries row is not there yet to take the focus (and with it the choice):
        // later cases already know that AI is on
        window.set_focus (app_list ().get_selected_row ());
        window.present ();
        plug.shown ();
    }

    public void run (void* fixture) {
        body ();
    }

    public void tear_down (void* fixture) {
        window.destroy ();
        window = null;
        stack = null;
        plug = null;
        while (MainContext.default ().iteration (false)) {
        }
    }
}

GenericArray<PanelCase> cases;

void add (TestSuite suite, string name, owned TestFunc body) {
    var panel = new PanelCase ((owned) body);
    cases.add (panel);
    suite.add (new TestCase (name, panel.set_up, panel.run, panel.tear_down));
}

/* Kept for the whole process and only stopped: disposing of a TestDBus waits half a minute for the shared connections */
TestDBus test_bus;

/* A session bus of the test's own, and no system bus, as nothing here uses one. Up before GTK starts, as the bus's
 * watcher must not inherit its drivers; up () clears the display, which GTK needs. */
void start_bus () {
    string[] kept = { "DISPLAY", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR" };
    string?[] values = {};
    foreach (unowned var name in kept) {
        values += Environment.get_variable (name);
    }
    test_bus = new TestDBus (TestDBusFlags.NONE);
    test_bus.up ();
    for (var i = 0; i < kept.length; i++) {
        if (values[i] != null) {
            Environment.set_variable (kept[i], values[i], true);
        }
    }
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent", true);
}

/* Stopping the bus closes the shared connections, which must not end the process first */
void stop_bus () {
    try {
        Bus.get_sync (BusType.SESSION).exit_on_close = false;
    } catch (IOError e) {
        error (e.message);
    }
    test_bus.stop ();
}

int main (string[] args) {
    // Everything the panel reaches for, under a folder of the test's own
    try {
        var dir = DirUtils.make_tmp ("notifications-test-XXXXXX");
        var socket = Path.build_filename (dir, "models.sock");
        Environment.set_variable ("OCULUS_MODELS_SOCKET", socket, true);
        var agent = Path.build_filename (dir, "agent");
        FileUtils.set_contents (agent, "#!/bin/sh\n[ \"$1\" = --ask-info ] || exit 1\n" +
            "echo '{\"id\":\"claude\",\"name\":\"Claude\",\"vendor\":\"Anthropic\",\"available\":true}'\n");
        FileUtils.chmod (agent, 0755);
        Environment.set_variable ("NOTIFICATIONS_AGENT_COMMAND", agent, true);
    } catch (Error e) {
        error ("%s", e.message);
    }

    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }
    start_bus ();
    if (!Gtk.init_check ()) {
        stop_bus ();
        return 77;
    }
    Adw.init ();
    Granite.init ();
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    var service = new FakeModels ();
    try {
        service.add_address (new UnixSocketAddress (Environment.get_variable ("OCULUS_MODELS_SOCKET")),
                             SocketType.STREAM, SocketProtocol.DEFAULT, null, null);
    } catch (Error e) {
        error ("%s", e.message);
    }

    cases = new GenericArray<PanelCase> ();
    var suite = new TestSuite ("notifications");
    add (suite, "apps", test_apps);
    add (suite, "list", test_list_order_and_search);
    add (suite, "choices", test_app_choices);
    add (suite, "do-not-disturb", test_do_not_disturb);
    add (suite, "search", test_search_results);
    add (suite, "summaries", test_summaries);
    add (suite, "agent-consent", test_agent_needs_consent);
    add (suite, "placeholder", test_placeholder);
    TestSuite.get_root ().add_suite ((owned) suite);
    var result = Test.run ();
    stop_bus ();
    return result;
}
