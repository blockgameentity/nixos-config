/*
 * focus-guard: listed applications cannot take the focus from another one.
 *
 * Unity opens and closes progress windows on its own while it imports, compiles
 * shaders or builds. Each one took the keyboard focus and landed on top of
 * whatever was in use. See docs/wayfire.md.
 *
 * While a different application is active, a window of a guarded application
 *  - gets no focus when it opens or when it asks for it itself,
 *  - is placed below the active window,
 *  - is reported as demanding attention, so the taskbar can show it.
 *
 * Clicks, alt-tab and the taskbar still focus it. Nothing changes while the
 * guarded application itself is active, or while nothing is.
 */
#include <fstream>
#include <set>
#include <sstream>
#include <string>

#include <wayfire/core.hpp>
#include <wayfire/nonstd/wlroots-full.hpp>
#include <wayfire/option-wrapper.hpp>
#include <wayfire/output.hpp>
#include <wayfire/plugin.hpp>
#include <wayfire/scene-operations.hpp>
#include <wayfire/seat.hpp>
#include <wayfire/signal-definitions.hpp>
#include <wayfire/toplevel-view.hpp>
#include <wayfire/util.hpp>
#include <wayfire/view-helpers.hpp>
#include <wayfire/view.hpp>
#include <wayfire/workspace-set.hpp>

class focus_guard_t : public wf::plugin_interface_t
{
    wf::option_wrapper_t<std::string> apps{"focus-guard/apps"};

    /* Windows that have finished opening, and those still at it: Wayfire focuses
     * a new toplevel only after its mapped signal. Never dereferenced. */
    std::set<wf::view_interface_t*> open_views, opening_views;
    wf::wl_idle_call idle_opened;

    static pid_t get_pid(wayfire_view view)
    {
        /* The Wayland client of every X11 window is Xwayland: ask for the X11 client. */
        if (auto surface = view->get_wlr_surface())
        {
            if (auto xw = wlr_xwayland_surface_try_from_wlr_surface(surface))
            {
                return xw->pid;
            }
        }

        pid_t pid = 0;
        if (auto client = view->get_client())
        {
            wl_client_get_credentials(client, &pid, nullptr, nullptr);
        }

        return pid;
    }

    bool is_guarded(wayfire_view view, pid_t pid)
    {
        /* By process name too: popups often have no app-id. */
        std::string process;
        if (pid > 0)
        {
            std::ifstream comm("/proc/" + std::to_string(pid) + "/comm");
            std::getline(comm, process);
        }

        const auto app_id = view->get_app_id();
        std::istringstream list{(std::string)apps};
        std::string name;
        while (list >> name)
        {
            if ((name == app_id) || (name == process))
            {
                return true;
            }
        }

        return false;
    }

    /* The window in use, if @view is a guarded one that must not disturb it. */
    wayfire_view get_protected_view(wayfire_view view)
    {
        auto active = wf::get_core().seat->get_active_view();
        if (!view || !active || (active == view) || !active->is_mapped() ||
            (active->role == wf::VIEW_ROLE_DESKTOP_ENVIRONMENT))
        {
            return nullptr;
        }

        const pid_t pid = get_pid(view);
        if (!is_guarded(view, pid) || (pid == get_pid(active)))
        {
            return nullptr;
        }

        return active;
    }

    wf::signal::connection_t<wf::view_focus_request_signal> on_focus_request =
        [=] (wf::view_focus_request_signal *ev)
    {
        /* Requests for a window that is already open come from the user (taskbar,
         * scripts) unless the client made them itself. */
        if (ev->carried_out || (!ev->self_request && open_views.count(ev->view.get())))
        {
            return;
        }

        if (!get_protected_view(ev->view))
        {
            return;
        }

        ev->carried_out = true;

        wf::view_hints_changed_signal hints;
        hints.view = ev->view;
        hints.demands_attention = true;
        ev->view->emit(&hints);
        wf::get_core().emit(&hints);
    };

    wf::signal::connection_t<wf::view_mapped_signal> on_mapped = [=] (wf::view_mapped_signal *ev)
    {
        opening_views.insert(ev->view.get());
        idle_opened.run_once([=] ()
        {
            open_views.merge(opening_views);
            opening_views.clear();
        });

        auto active = get_protected_view(ev->view);
        if (!active)
        {
            return;
        }

        /* Popups live in a layer above all windows. Move this one down. */
        auto output = ev->view->get_output();
        if ((ev->view->role == wf::VIEW_ROLE_UNMANAGED) && output && output->wset())
        {
            wf::scene::readd_front(output->wset()->get_node(), ev->view->get_root_node());
        }

        wf::view_bring_to_front(active);
    };

    wf::signal::connection_t<wf::view_unmapped_signal> on_unmapped = [=] (wf::view_unmapped_signal *ev)
    {
        open_views.erase(ev->view.get());
        opening_views.erase(ev->view.get());
    };

  public:
    void init() override
    {
        for (auto& view : wf::get_core().get_all_views())
        {
            if (view->is_mapped())
            {
                open_views.insert(view.get());
            }
        }

        wf::get_core().connect(&on_focus_request);
        wf::get_core().connect(&on_mapped);
        wf::get_core().connect(&on_unmapped);
    }
};

DECLARE_WAYFIRE_PLUGIN(focus_guard_t);
