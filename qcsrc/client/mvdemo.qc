#include "mvdemo.qh"

// Multiview demo playback, CSQC side. See client/mvdemo.qh.

bool MVD_Detect()
{
	return isdemo() && cvar("cl_demo_multiview") >= 1;
}

bool MVD_SeekingNow()
{
	return MVD_Detect() && cvar("cl_demo_seeking") != 0;
}

// ---- stuffcmd filter ----

bool MVD_FilterActive()
{
	// also on an engine without multiview support: the file's base stream is the recorder's
	return mvd_active || (isdemo() && mvd_stream);
}

const string MVD_CVARNAME_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_";

bool MVD_CharsetOK(string s, string allowed)
{
	for (int i = 0, n = strlen(s); i < n; ++i)
		if (strstrofs(allowed, substring(s, i, 1), 0) < 0)
			return false;
	return true;
}

// a "_name" temporary cvar name: not an engine cvar (_cl_name, _cl_color, _cl_rate, _snd_mixahead ...),
// not archived, and not the playback's own state (_cl_mvdemo_*): the temporaries the server sets are
// game cvars like _teams_available, _nextmap, _vehicles_shownchasemessage
bool MVD_StuffTempCvarName(string s)
{
	if (!(strlen(s) >= 2 && substring(s, 0, 1) == "_" && MVD_CharsetOK(s, MVD_CVARNAME_CHARS)))
		return false;
	if (substring(s, 0, 4) == "_cl_")
		return false;
	int t = cvar_type(s);
	return !(t & (CVAR_TYPEFLAG_ENGINE | CVAR_TYPEFLAG_SAVED | CVAR_TYPEFLAG_READONLY));
}

// a value that can be re-emitted inside double quotes
bool MVD_StuffValueSafe(string s)
{
	return strstrofs(s, "\"", 0) < 0 && strstrofs(s, "\n", 0) < 0 && strstrofs(s, "\r", 0) < 0
		&& strstrofs(s, ";", 0) < 0 && strstrofs(s, "$", 0) < 0;
}

// one line: the allowed command rebuilt from its tokens, or "" (dropped)
string MVD_FilterStuffLine(string line)
{
	// chaining or expansion: the console would run whatever follows an allowed first command
	if (strstrofs(line, ";", 0) >= 0 || strstrofs(line, "$", 0) >= 0)
		return "";
	int n = tokenize_console(line);
	if (n == 0)
		return "";
	string c = argv(0);
	if ((c == "set" || c == "settemp") && n == 3 && MVD_StuffTempCvarName(argv(1)) && MVD_StuffValueSafe(argv(2)))
		return sprintf("%s %s \"%s\"\n", c, argv(1), argv(2));
	if (c == "cl_cmd" && n == 4 && argv(1) == "settemp" && MVD_StuffTempCvarName(argv(2)) && MVD_StuffValueSafe(argv(3)))
		return sprintf("cl_cmd settemp %s \"%s\"\n", argv(2), argv(3));
	if (c == "infobar" && n == 3 && MVD_CharsetOK(argv(1), "0123456789.-") && argv(1) != "" && MVD_StuffValueSafe(argv(2)))
		return sprintf("infobar %s \"%s\"\n", ftos(stof(argv(1))), argv(2));
	if (c == "cl_particles_reloadeffects" && n == 1)
		return "cl_particles_reloadeffects\n";
	if (c == "defer" && n == 2 && argv(1) == "clear")
		return "defer clear\n";
	return "";
}

string MVD_FilterStuffCmd(string msg)
{
	string out = "";
	string rest = msg;
	while (rest != "")
	{
		int p = strstrofs(rest, "\n", 0);
		string line = (p < 0) ? rest : substring(rest, 0, p);
		rest = (p < 0) ? "" : substring(rest, p + 1, -1);
		if (line == "" || line == "\r" || substring(line, 0, 2) == "//") // "//": timeline events
			continue;
		string r = MVD_FilterStuffLine(line);
		if (r == "")
		{
			LOG_DEBUGF("mvdemo: dropped stuffcmd %s", line);
			continue;
		}
		out = strcat(out, r);
	}
	return out;
}
