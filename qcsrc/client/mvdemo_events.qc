#include "mvdemo_events.qh"

#include <client/mvdemo.qh>

int    mvd_ev_fh = -1;
int    mvd_ev_empties;
int    mvd_ev_lines;
float  mvd_ev_cost; // test: the most real time one frame's slice took
float  mvd_ev_cost2; // the second most
int    mvd_ev_frames;
int    mvd_ev_buf = -1; // the event lines found, for the cache
string mvd_ev_mid;
int    mvd_mk_pov = -1;
vector mvd_mk_occ;
string mvd_ev_toks[256];

const string MVD_EV_CACHEDIR = "mvdemo_cache/";
const int MVD_EV_LINES_PER_FRAME = 20000;
const float MVD_EV_FRAME_BUDGET = 0.003; // real seconds of scanning per frame
const int MVD_EV_EOF_EMPTIES = 20000; // fgets gives "" at the end of the file, but also for binary lines

bool MVD_EvChars(string s, string allowed)
{
	for (int i = 0, n = strlen(s); i < n; ++i)
		if (strstrofs(allowed, substring(s, i, 1), 0) < 0)
			return false;
	return true;
}

string MVD_EvCachePath()
{
	if (mvd_ev_mid == "" || !MVD_EvChars(mvd_ev_mid, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"))
		return "";
	// the match id alone can repeat (servers started together): the length tells such demos apart
	return strcat(MVD_EV_CACHEDIR, mvd_ev_mid, sprintf("_%d", rint(cvar("cl_demo_length") * 1000)), ".txt");
}

void MVD_EventsReset()
{
	if (mvd_ev_fh >= 0) fclose(mvd_ev_fh);
	mvd_ev_fh = -1;
	if (mvd_ev_buf >= 0) buf_del(mvd_ev_buf);
	mvd_ev_buf = -1;
	if (mvd_ev_kbuf >= 0) buf_del(mvd_ev_kbuf);
	if (mvd_ev_jbuf >= 0) buf_del(mvd_ev_jbuf);
	if (mvd_ev_sbuf >= 0) buf_del(mvd_ev_sbuf);
	mvd_ev_sbuf = buf_create();
	mvd_ev_kbuf = buf_create();
	mvd_ev_jbuf = buf_create();
	if (mvd_ev_ebuf >= 0) buf_del(mvd_ev_ebuf);
	mvd_ev_ebuf = buf_create();
	for (int i = 0; i < mvd_evd_n; ++i)
	{
		strunzone(mvd_evd_name[i]);
		strunzone(mvd_evd_label[i]);
		strunzone(mvd_evd_icon[i]);
	}
	mvd_evd_n = 0;
	mvd_mk_n = 0;
	mvd_mk_pov = -1;
	mvd_ev_state = 0;
	mvd_ev_empties = 0;
	mvd_ev_lines = 0;
	mvd_ev_cost = mvd_ev_cost2 = 0;
	mvd_ev_frames = 0;
}

int MVD_EventDefIndex(string name)
{
	for (int i = 0; i < mvd_evd_n; ++i)
		if (mvd_evd_name[i] == name)
			return i;
	return -1;
}

// d:name:a|p:r:g:b:label[:icon] or e:t:name:e; the demo is untrusted: only plain characters are taken
void MVD_EventsTokenDefined(string tok)
{
	if (strlen(tok) > 160 || !MVD_EvChars(tok, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789:._-")) return;
	int n = tokenizebyseparator(tok, ":");
	if (argv(0) == "e" && n == 4)
	{
		int d = MVD_EventDefIndex(argv(2));
		if (d >= 0)
			bufstr_add(mvd_ev_ebuf, sprintf("%s %d %d", argv(1), d, stoi(argv(3))), true);
	}
	else if (argv(0) == "d" && (n == 7 || n == 8) && mvd_evd_n < MVD_EVDEF_MAX && MVD_EventDefIndex(argv(1)) < 0)
	{
		mvd_evd_name[mvd_evd_n] = strzone(argv(1));
		mvd_evd_all[mvd_evd_n] = (argv(2) == "a");
		mvd_evd_color[mvd_evd_n] = vec3(bound(0, stof(argv(3)), 1), bound(0, stof(argv(4)), 1), bound(0, stof(argv(5)), 1));
		mvd_evd_label[mvd_evd_n] = strzone(strreplace("_", " ", argv(6)));
		// the name of a picture, never a path
		mvd_evd_icon[mvd_evd_n] = strzone((n == 8 && strstrofs(argv(7), ".", 0) < 0) ? argv(7) : "");
		++mvd_evd_n;
	}
}

// one token j:t:e / k:t:a:v / s:w:t / d:... / e:...; unknown ones are ignored
void MVD_EventsToken(string tok)
{
	string k2 = substring(tok, 0, 2);
	if (k2 == "d:" || k2 == "e:") { MVD_EventsTokenDefined(tok); return; }
	if (strlen(tok) > 48 || !MVD_EvChars(tok, "jks:0123456789.-")) return;
	int n = tokenizebyseparator(tok, ":");
	string kind = argv(0);
	if (kind == "k" && n == 4)
		bufstr_add(mvd_ev_kbuf, strcat(argv(1), " ", argv(2), " ", argv(3)), true);
	else if (kind == "j" && n == 3)
		bufstr_add(mvd_ev_jbuf, strcat(argv(1), " ", argv(2)), true);
	else if (kind == "s" && n == 3)
		bufstr_add(mvd_ev_sbuf, strcat(argv(1), " ", argv(2)), true);
}

// "//MVEV1 <matchid> <tokens...>"; true for the end line
bool MVD_EventsLine(string l)
{
	if (substring(l, 0, 8) != "//MVEV1 ") return false;
	int n = tokenizebyseparator(l, " ");
	if (n < 2 || (argv(1) != mvd_ev_mid && argv(1) != "-")) return false;
	if (n >= 3 && argv(2) == "end") return true;
	// tokenizebyseparator is reused per token: copy the tokens first
	n = min(n, 256);
	for (int i = 2; i < n; ++i)
		mvd_ev_toks[i] = argv(i);
	for (int i = 2; i < n; ++i)
		MVD_EventsToken(mvd_ev_toks[i]);
	return false;
}

void MVD_EventsFinish(bool found)
{
	if (mvd_ev_fh >= 0) fclose(mvd_ev_fh);
	mvd_ev_fh = -1;
	mvd_ev_state = found ? 2 : 0;
	string cache = MVD_EvCachePath();
	if (cache != "" && mvd_ev_buf >= 0)
	{
		// also remember a demo without events, so the client VM restart of a seek does not rescan it
		int fh = fopen(cache, FILE_WRITE);
		if (fh >= 0)
		{
			for (int i = 0, n = (found ? buf_getsize(mvd_ev_buf) : 0); i < n; ++i)
				fputs(fh, strcat(bufstr_get(mvd_ev_buf, i), "\n"));
			fputs(fh, strcat("//MVEV1 ", mvd_ev_mid, (found ? " end\n" : " none\n")));
			fclose(fh);
		}
	}
	if (mvd_ev_buf >= 0) buf_del(mvd_ev_buf);
	mvd_ev_buf = -1;
	// sprintf takes at most 8 arguments
	MVD_TestEvent("events", strcat(sprintf("cost=%.2fms/%.2fms frames=%d lines=%d ", mvd_ev_cost * 1000, mvd_ev_cost2 * 1000, mvd_ev_frames, mvd_ev_lines),
		sprintf("found=%d kills=%d joins=%d starts=%d defs=%d defined=%d", found, buf_getsize(mvd_ev_kbuf), buf_getsize(mvd_ev_jbuf), buf_getsize(mvd_ev_sbuf), mvd_evd_n, buf_getsize(mvd_ev_ebuf))));
}

void MVD_EventsStart()
{
	MVD_EventsReset();
	strcpy(mvd_ev_mid, cvar_string("cl_demo_mvmatchid")); // kept across frames
	string cache = MVD_EvCachePath();
	if (cache != "")
	{
		int fh = fopen(cache, FILE_READ);
		if (fh >= 0)
		{
			bool done = false, none = false;
			for (string l; (l = fgets(fh)); )
			{
				if (l == strcat("//MVEV1 ", mvd_ev_mid, " none")) { none = true; break; }
				if (MVD_EventsLine(l)) { done = true; break; }
			}
			fclose(fh);
			if (none)
				return; // known to have no events
			if (done)
			{
				mvd_ev_state = 2;
				return;
			}
			MVD_EventsReset(); // incomplete cache: scan the demo
			strcpy(mvd_ev_mid, cvar_string("cl_demo_mvmatchid")); // kept across frames
		}
	}
	string f = cvar_string("cl_demo_mvfile");
	if (f == "") return;
	mvd_ev_fh = fopen(f, FILE_READ);
	if (mvd_ev_fh < 0) return;
	mvd_ev_buf = buf_create();
	mvd_ev_state = 1;
}

void MVD_EventsStep()
{
	if (mvd_ev_state != 1) return;
	float t0 = gettime(GETTIME_HIRES);
	for (int i = 0; i < MVD_EV_LINES_PER_FRAME; ++i)
	{
		if (!(i & 15) && i && gettime(GETTIME_HIRES) - t0 > MVD_EV_FRAME_BUDGET)
			break;
		string l = fgets(mvd_ev_fh);
		++mvd_ev_lines;
		if (l == "")
		{
			if (++mvd_ev_empties > MVD_EV_EOF_EMPTIES)
			{
				MVD_EventsFinish(buf_getsize(mvd_ev_kbuf) + buf_getsize(mvd_ev_jbuf) + buf_getsize(mvd_ev_sbuf) > 0); // no end line: the recording was cut short
				return;
			}
			continue;
		}
		mvd_ev_empties = 0;
		if (substring(l, 0, 8) != "//MVEV1 ") continue;
		if (MVD_EventsLine(l))
		{
			MVD_EventsFinish(true);
			return;
		}
		bufstr_add(mvd_ev_buf, l, true);
	}
	float dt = gettime(GETTIME_HIRES) - t0;
	++mvd_ev_frames;
	if (dt > mvd_ev_cost) { mvd_ev_cost2 = mvd_ev_cost; mvd_ev_cost = dt; }
	else if (dt > mvd_ev_cost2) mvd_ev_cost2 = dt;
}

// the occupant of slot entnum e at server time now: [x, y) from the joins
vector MVD_EventsOccupancy(int e, float now)
{
	float occ_from = -1000000000, occ_to = 1000000000;
	int n = buf_getsize(mvd_ev_jbuf);
	for (int i = 0; i < n; ++i)
	{
		tokenize_console(bufstr_get(mvd_ev_jbuf, i));
		if (stoi(argv(1)) != e) continue;
		float jt = stof(argv(0));
		if (jt <= now) { if (jt > occ_from) occ_from = jt; }
		else if (jt < occ_to) occ_to = jt;
	}
	return vec2(occ_from, occ_to);
}

void MVD_EventsAddMark(float t, int type, int e)
{
	if (mvd_mk_n >= MVD_MK_MAX) return;
	mvd_mk_t[mvd_mk_n] = t;
	mvd_mk_type[mvd_mk_n] = type;
	mvd_mk_ent[mvd_mk_n] = e;
	++mvd_mk_n;
}

void MVD_EventsMarks(int pov, float now)
{
	if (mvd_ev_state != 2) { mvd_mk_n = 0; mvd_mk_pov = -1; return; }
	pov = max(0, pov); // 0 = free camera: only the events for all
	vector occ = pov ? MVD_EventsOccupancy(pov, now) : '0 0 0';
	if (pov == mvd_mk_pov && occ == mvd_mk_occ) return;
	mvd_mk_pov = pov;
	mvd_mk_occ = occ;
	mvd_mk_n = 0;
	for (int i = 0, n = (pov ? buf_getsize(mvd_ev_kbuf) : 0); i < n; ++i)
	{
		tokenize_console(bufstr_get(mvd_ev_kbuf, i));
		float et = stof(argv(0));
		if (et < occ.x || et >= occ.y) continue;
		if (stoi(argv(1)) == pov) MVD_EventsAddMark(et, MVD_MK_KILL, pov);
		else if (stoi(argv(2)) == pov) MVD_EventsAddMark(et, MVD_MK_DEATH, pov);
	}
	// after the kills: a flag carrier kill is drawn over the kill
	for (int i = 0, n = buf_getsize(mvd_ev_ebuf); i < n; ++i)
	{
		tokenize_console(bufstr_get(mvd_ev_ebuf, i));
		float et = stof(argv(0));
		int d = stoi(argv(1)), e = stoi(argv(2));
		if (mvd_evd_all[d] || (pov && e == pov && et >= occ.x && et < occ.y))
			MVD_EventsAddMark(et, d, e);
	}
}
