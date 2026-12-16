// helicord-setup: the installer window. It only shows things; the work is in
// install/setup.zig, called through setup.h.

#include <wx/dirdlg.h>
#include <wx/richmsgdlg.h>
#include <wx/wx.h>

#include <string>
#include <thread>

#include "setup.h"

class SetupFrame : public wxFrame {
public:
    SetupFrame()
        : wxFrame(nullptr, wxID_ANY, "Helicord Setup", wxDefaultPosition, wxDefaultSize,
                  wxDEFAULT_FRAME_STYLE & ~(wxRESIZE_BORDER | wxMAXIMIZE_BOX)) {
        auto *panel = new wxPanel(this);
        auto *grid = new wxFlexGridSizer(2, FromDIP(wxSize(16, 8)));
        discord_ = addRow(panel, grid, "Discord:");
        installed_ = addRow(panel, grid, "Installed:");
        available_ = addRow(panel, grid, "This installer:");

        message_ = new wxStaticText(panel, wxID_ANY, "", wxDefaultPosition, wxDefaultSize, wxST_NO_AUTORESIZE);
        // Room for the longest message, so the window never changes size.
        message_->SetMinSize(wxSize(FromDIP(400), 4 * GetCharHeight()));

        auto *buttons = new wxBoxSizer(wxHORIZONTAL);
        install_ = addButton(panel, buttons, "Reinstall");
        uninstall_ = addButton(panel, buttons, "Uninstall");
        check_ = addButton(panel, buttons, "Check for updates");
        find_ = addButton(panel, buttons, "Find Discord...");
        buttons->AddStretchSpacer();
        launch_ = addButton(panel, buttons, "Launch");

        auto *column = new wxBoxSizer(wxVERTICAL);
        column->Add(grid);
        column->Add(message_, wxSizerFlags().Expand().Border(wxTOP, FromDIP(16)));
        column->Add(buttons, wxSizerFlags().Expand().Border(wxTOP, FromDIP(8)));
        auto *outer = new wxBoxSizer(wxVERTICAL);
        outer->Add(column, wxSizerFlags(1).Expand().Border(wxALL, FromDIP(16)));
        panel->SetSizer(outer);
        outer->SetSizeHints(this);

        install_->Bind(wxEVT_BUTTON, [this](wxCommandEvent &) { run(HELI_INSTALL, "Installing..."); });
        uninstall_->Bind(wxEVT_BUTTON, [this](wxCommandEvent &) { uninstall(); });
        launch_->Bind(wxEVT_BUTTON, [this](wxCommandEvent &) { run(HELI_LAUNCH, "Starting Discord..."); });
        find_->Bind(wxEVT_BUTTON, [this](wxCommandEvent &) { findDiscord(); });
        check_->Bind(wxEVT_BUTTON, [this](wxCommandEvent &) {
            if (update_found_) run(HELI_UPDATE, "Updating...");
            else run(HELI_CHECK, "Checking...");
        });
        // Closing in the middle would leave the change to be undone by the
        // next run; it only takes a moment, so wait.
        Bind(wxEVT_CLOSE_WINDOW, [this](wxCloseEvent &e) {
            if (busy_ && e.CanVeto()) e.Veto();
            else e.Skip();
        });

        refresh(true);
    }

private:
    wxStaticText *addRow(wxWindow *parent, wxSizer *grid, const char *label) {
        grid->Add(new wxStaticText(parent, wxID_ANY, label));
        auto *value = new wxStaticText(parent, wxID_ANY, "");
        grid->Add(value);
        return value;
    }

    wxButton *addButton(wxWindow *parent, wxSizer *row, const char *label) {
        auto *button = new wxButton(parent, wxID_ANY, label);
        row->Add(button, wxSizerFlags().Border(wxRIGHT, FromDIP(8)));
        return button;
    }

    void say(const wxString &text) {
        message_->SetLabelText(text);
        message_->Wrap(message_->GetMinSize().x);
    }

    void refresh(bool show_message) {
        char message[512];
        const bool ok = heli_get_state(&state_, message) != 0;
        if (show_message || !ok) say(wxString::FromUTF8(message));

        const wxString discord = wxString::FromUTF8(state_.discord);
        discord_->SetLabelText(discord.empty() ? wxString("Phoenix not found")
                                               : discord + (state_.discord_supported ? ", supported" : ", not supported yet"));
        wxString installed = "No";
        if (state_.is_installed) {
            installed = state_.installed[0] ? wxString::FromUTF8(state_.installed) : wxString("Unknown version");
            if (state_.damaged) installed += ", damaged";
            else if (state_.displaced) installed += ", turned off by a Discord update";
        }
        installed_->SetLabelText(installed);
        available_->SetLabelText(state_.available[0] ? wxString::FromUTF8(state_.available) : wxString("No files to install"));

        install_->SetLabel(!state_.is_installed ? "Install"
                           : state_.compare > 0 ? "Update"
                           : state_.compare < 0 ? "Downgrade"
                                                : "Reinstall");
        check_->SetLabel(update_found_ ? "Download update" : "Check for updates");
        check_->Show(state_.can_update != 0);
#ifdef __WXGTK__
        // Packages put it in different places. On Windows it's always in one.
        find_->Show(discord.empty());
#else
        find_->Hide();
#endif
        install_->Enable(!busy_ && state_.available[0]);
        uninstall_->Enable(!busy_ && state_.is_installed);
        launch_->Enable(!busy_ && state_.is_installed);
        check_->Enable(!busy_ && state_.is_installed);
        find_->Enable(!busy_);
        install_->GetParent()->Layout();
    }

    // Installing writes it down for the launcher.
    void findDiscord() {
        wxDirDialog ask(this, "The folder Discord is in", "", wxDD_DEFAULT_STYLE | wxDD_DIR_MUST_EXIST);
        if (ask.ShowModal() != wxID_OK) return;
        wxSetEnv("HELICORD_DISCORD", ask.GetPath());
        refresh(true);
        if (!state_.discord[0]) {
            wxUnsetEnv("HELICORD_DISCORD");
            say("There's no Discord Phoenix in that folder.");
        } else if (state_.is_installed) run(HELI_INSTALL, "Saving...");
    }

    void uninstall() {
        wxRichMessageDialog ask(this, "Remove Helicord?", "Helicord Setup", wxYES_NO | wxNO_DEFAULT | wxICON_QUESTION);
        ask.SetYesNoLabels("Uninstall", "Cancel");
        ask.ShowCheckBox("Also remove settings, logs and plugins");
        if (ask.ShowModal() == wxID_YES) run(ask.IsCheckBoxChecked() ? HELI_PURGE : HELI_UNINSTALL, "Uninstalling...");
    }

    void run(heli_action action, const char *doing) {
        busy_ = true;
        say(doing);
        for (wxButton *b : {install_, uninstall_, check_, find_, launch_}) b->Disable();
        std::thread([this, action] {
            char message[512];
            const int result = heli_run(action, message);
            // The frame can't close while busy_, so it's still there.
            CallAfter([this, action, result, text = std::string(message)] {
                busy_ = false;
                update_found_ = action == HELI_CHECK && result == 2;
                say(wxString::FromUTF8(text.c_str()));
                refresh(false);
            });
        }).detach();
    }

    heli_state state_{};
    bool busy_ = false;
    bool update_found_ = false;
    wxStaticText *discord_, *installed_, *available_, *message_;
    wxButton *install_, *uninstall_, *check_, *find_, *launch_;
};

class SetupApp : public wxApp {
public:
    bool OnInit() override {
        SetAppearance(Appearance::System);
        (new SetupFrame)->Show();
        return true;
    }
};

wxIMPLEMENT_APP(SetupApp);
