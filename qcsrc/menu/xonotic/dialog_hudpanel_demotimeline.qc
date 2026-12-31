#include "dialog_hudpanel_demotimeline.qh"

#include "textlabel.qh"
#include "checkbox.qh"
#include "slider.qh"

void XonoticHUDDemoTimelineDialog_fill(entity me)
{
	entity e;
	string panelname = "demotimeline";

	dialog_hudpanel_main_checkbox(me, panelname);

	dialog_hudpanel_main_settings(me, panelname);

	me.TR(me);
		me.TD(me, 1, 1.4, e = makeXonoticTextLabel(0, _("Timeline height:")));
		me.TD(me, 1, 2.6, e = makeXonoticSlider(0.1, 1, 0.05, "hud_panel_demotimeline_timeline_height"));
	me.TR(me);
		me.TD(me, 1, 1.4, e = makeXonoticTextLabel(0, _("Font scale:")));
		me.TD(me, 1, 2.6, e = makeXonoticSlider(0.5, 2, 0.1, "hud_panel_demotimeline_fontscale"));
	me.TR(me);
		me.TD(me, 1, 4, e = makeXonoticCheckBox(0, "hud_panel_demotimeline_showhelp", _("Show the key help line")));
	me.TR(me);
		me.TD(me, 1, 4, e = makeXonoticCheckBox(0, "cl_demo_timeline_cursor", _("Show the mouse cursor during demo playback")));
}
