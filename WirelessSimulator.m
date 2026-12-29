classdef WirelessSimulator < matlab.apps.AppBase
    % WirelessSimulator Unified GUI for all wireless communication projects.
    % Builds an app_settings struct and passes it to sim_head().
    %
    % Works with any project that implements saved_profiles() and sim_head(app_settings).

    % Every project now writes to this one merged results table (server-side
    % consolidation of the old per-project results_twc/results_music/
    % otfs_journal/sim_results tables) - it's fixed, not a GUI option.
    properties (Constant, Access = private)
        ResultsTableName = 'sim_lookup'
        FrameSplitTooltip = ['Give points with a low error rate more frames than points with a high one. ' ...
            'Each point is judged by its stored value of the metric on the right after every save; ' ...
            'a point with no data yet starts on the high-rate count. Not available with a Runtime statistic.']
        % Every statistic the Statistic dropdown can offer; updateStatisticItems narrows it per profile
        AllStatistics = {'BER', 'SER', 'FER', 'Thr', 'Thr_coded', 'Thr_coded_cw', 'BER_info', 'FER_info', 'CWER', 'LDPC_conv', 'RX_iters', 'recon_mse', 'recon_mse_r1', 'Runtime: estimator', 'Runtime: Hhat reconstruction', 'Runtime: estimator + Hhat', 'Runtime: estimator per call', 'Runtime: detector', 'PAPR: median', 'PAPR: 99.9th percentile'}
    end

    % Internal state (not UI components)
    properties (Access = private)
        AllProfiles     cell = {}
        AllProfileNames cell = {}
        StorageView     table = table()   % storage_view rows behind the Storage table
    end

    % UI Components
    properties (Access = public)
        UIFigure                         matlab.ui.Figure

        % Sidebar
        SidebarPanel                     matlab.ui.container.Panel
        ProfileHeaderLabel               matlab.ui.control.Label
        ProfileSearchField               matlab.ui.control.EditField
        ProfileListBox                   matlab.ui.control.ListBox
        ReloadProfilesButton             matlab.ui.control.Button

        % Content header
        ProfileTitleLabel                matlab.ui.control.Label
        ProfileSubtitleLabel             matlab.ui.control.Label
        ProfileDetailsButton             matlab.ui.control.Button
        FrameCountsButton                matlab.ui.control.Button

        % Run card
        RunPanel                         matlab.ui.container.Panel
        NumberofTrialsEditField          matlab.ui.control.NumericEditField
        NumberofTrialsEditFieldLabel     matlab.ui.control.Label
        TrialsPerIterationEditField      matlab.ui.control.NumericEditField
        TrialsPerIterationEditFieldLabel matlab.ui.control.Label
        ParallelizationCheckBox          matlab.ui.control.CheckBox
        IgnoreErrorsCheckBox             matlab.ui.control.CheckBox
        IterativelyRenderCheckBox        matlab.ui.control.CheckBox
        DeleteSelectedConfigsCheckBox    matlab.ui.control.CheckBox
        DontSaveCheckBox                 matlab.ui.control.CheckBox
        SwarmCheckBox                    matlab.ui.control.CheckBox
        SwarmWorkersEditField            matlab.ui.control.NumericEditField

        % Storage card
        StoragePanel                     matlab.ui.container.Panel
        StorageTable                     matlab.ui.control.Table
        StorageApplyButton               matlab.ui.control.Button
        StorageRefreshExcelButton        matlab.ui.control.Button
        StorageReloadButton              matlab.ui.control.Button

        % Frames per point card (was Adaptive stopping)
        ConvergencePanel                 matlab.ui.container.Panel
        FrameSplitCheckBox               matlab.ui.control.CheckBox
        FrameSplitMetricDropDown         matlab.ui.control.DropDown
        FrameSplitThresholdEditField     matlab.ui.control.NumericEditField
        FrameSplitThresholdLabel         matlab.ui.control.Label
        FramesHighBerEditField           matlab.ui.control.NumericEditField
        FramesHighBerLabel               matlab.ui.control.Label
        FramesLowBerEditField            matlab.ui.control.NumericEditField
        FramesLowBerLabel                matlab.ui.control.Label
        FramesUnitLabel                  matlab.ui.control.Label

        % Output card
        OutputPanel                      matlab.ui.container.Panel
        FigureStatisticDropDown          matlab.ui.control.DropDown
        FigureStatisticDropDownLabel     matlab.ui.control.Label
        VisualizationTypeDropDown        matlab.ui.control.DropDown
        VisualizationTypeDropDownLabel   matlab.ui.control.Label
        LegendLocationDropDown           matlab.ui.control.DropDown
        LegendLocationDropDownLabel      matlab.ui.control.Label
        YLimitsLabel                     matlab.ui.control.Label
        YLimMinEditField                 matlab.ui.control.NumericEditField
        YLimMaxEditField                 matlab.ui.control.NumericEditField

        % Status strip + actions
        ProgressTrackPanel               matlab.ui.container.Panel
        ProgressFillPanel                matlab.ui.container.Panel
        StatusLine1Label                 matlab.ui.control.Label
        StatusLine2Label                 matlab.ui.control.Label
        SimulateButton                   matlab.ui.control.Button
        GenerateFigureButton             matlab.ui.control.Button
    end

    % Callbacks
    methods (Access = private)

        function startupFcn(app)
            % A fresh console on launch and on Simulate / Generate Figure,
            % so what is on screen belongs to the action just taken.
            clc;
            refreshProfiles(app);
            refreshStorage(app);
            setStatus(app, "Ready.", false);
        end

        %% Storage card: this computer's result stores (storage step 7a, notes/STORAGE_BACKENDS_PLAN.md 8 and 13b)

        function refreshStorage(app)
            % Rows from storage_view; a computer without a registry entry shows a note instead
            try
                V = storage_view();
            catch ME
                app.StorageTable.Data = {false, [], '', '', char("Could not read the store list: " + ME.message)};
                return;
            end
            app.StorageView = V;
            app.StoragePanel.Title = char("STORAGE  " + host_id());

            % One table row per store; the primary row is shown but not editable (StorageTableCellEdit puts it back)
            if height(V) == 0
                app.StorageTable.Data = {false, [], '', '', 'This computer has no entry in db_sources.json.'};
                return;
            end
            app.StorageTable.Data = [num2cell(V.use), num2cell(V.order), cellstr(V.kind), cellstr(V.location), cellstr(V.status)];
        end

        function StorageTableCellEdit(app, event)
            % Only Use and Order are edited, never on the primary row; edits stay in the panel until Apply
            r = event.Indices(1); c = event.Indices(2);
            V = app.StorageView;
            if r > height(V) || V.locked(r)
                app.StorageTable.Data{r, c} = event.PreviousData;
                setStatus(app, "The primary store can not be changed here (that is a migration).", true);
                return;
            end
            if c == 1, V.use(r) = logical(event.NewData); end
            if c == 2, V.order(r) = double(event.NewData); end
            app.StorageView = V;
        end

        function StorageApplyButtonPushed(app, ~)
            % Confirm, save stores.json (storage_apply), then offer to build any new SQLite or text mirror
            V = app.StorageView;
            if height(V) == 0, return; end
            msg = sprintf(['Save this computer''s store list?\n\nMirrors in use: %s\n\n' ...
                'A removed mirror only leaves the list; its files stay on disk. ' ...
                'A new SQLite or text mirror gets no writes until it is built from the primary.'], ...
                strjoin(V.kind(V.use & ~V.locked) + " (" + V.location(V.use & ~V.locked) + ")", ", "));
            if ~strcmp(uiconfirm(app.UIFigure, msg, 'Storage', 'Options', {'Save', 'Cancel'}, 'DefaultOption', 2), 'Save')
                return;
            end
            try
                out = storage_apply(V);
            catch ME
                showErrorDialog(app, ME);
                refreshStorage(app);
                return;
            end

            % New SQLite or text mirrors: build now, under the collection hold (store_resync needs it)
            if ~isempty(out.new_mirrors)
                buildNewMirrors(app, out);
            elseif ~isempty(out.new_excel)
                setStatus(app, "Saved. The Excel mirror is written at the end of the next run, or with Refresh Excel.", false);
            else
                setStatus(app, "Store list saved.", false);
            end
            refreshStorage(app);
        end

        function buildNewMirrors(app, out)
            % Build each new mirror from the primary with store_resync, taking the hold only if it isn't already there
            cws = fileparts(fileparts(mfilename('fullpath')));
            hold_file = fullfile(cws, 'collectors', "HOLD_" + host_id());
            note = "";
            if out.others_running > 0
                note = sprintf('\n\n%d other MATLAB process(es) are running here. A collector among them keeps writing, so the build will not match and the mirror stays stale: build it after they finish.', out.others_running);
            end
            msg = sprintf('Build the new mirror(s) from the primary now?%s', note);
            if ~strcmp(uiconfirm(app.UIFigure, msg, 'Storage', 'Options', {'Build now', 'Later'}, 'DefaultOption', 2), 'Build now')
                setStatus(app, "Saved. New mirror(s) stay stale until built (store_resync under the hold).", false);
                return;
            end

            % The hold stops new collectors while the copy is made; removed afterwards only if this made it
            made_hold = ~isfile(hold_file);
            if made_hold
                fid = fopen(hold_file, 'w'); fprintf(fid, 'GUI: building a new mirror (%s)', char(datetime('now'))); fclose(fid);
            end
            ok = true;
            for i = 1:numel(out.new_mirrors)
                try
                    r = store_resync(out.new_mirrors(i));
                    ok = ok && r.ok;
                catch ME
                    ok = false;
                    disp(getReport(ME, 'extended', 'hyperlinks', 'off'));
                end
            end
            if made_hold, delete(hold_file); end
            if ok
                setStatus(app, "Saved, and the new mirror(s) were built and checked.", false);
            else
                setStatus(app, "Saved, but a new mirror did not build cleanly; it stays stale (see Command Window).", true);
            end
        end

        function StorageRefreshExcelButtonPushed(app, ~)
            % Rewrite this computer's Excel mirrors from the primary now
            setStatus(app, "Refreshing Excel...", false);
            drawnow;
            store_flush("excel");
            refreshStorage(app);
            setStatus(app, "Excel refresh done (see the Status column).", false);
        end

        %% Profile list: population, filtering, subtitle text

        function refreshProfiles(app)
            [profiles, names] = saved_profiles();
            % saved_profiles() may return profile_names as either a cell
            % array of char/string or a string array depending on project;
            % normalize to cellstr so {i} indexing works everywhere below.
            if ~iscell(names)
                names = cellstr(names);
            end
            app.AllProfiles = profiles;
            app.AllProfileNames = names;
            applyProfileFilter(app, '');
        end

        function applyProfileFilter(app, filterText)
            names = app.AllProfileNames;
            idx = 1:numel(names);
            if ~isempty(filterText)
                mask = contains(lower(string(names)), lower(string(filterText)));
                idx = idx(mask);
            end
            items = cell(1, numel(idx));
            for k = 1:numel(idx)
                i = idx(k);
                % PREFIX IS `i`, THE INDEX INTO all_profiles -- NOT `k`, the
                % row's position in the filtered list. With a filter active
                % the two differ, and a number that renumbers itself as you
                % type in the search box would be worse than no number at
                % all: the /render-figure skill takes this index as its only
                % argument, so it has to mean the same thing in every view.
                items{k} = sprintf('%d. %s\n%s', i, names{i}, ...
                    profileSubtitle(app, app.AllProfiles{i}));
            end
            prevValue = app.ProfileListBox.Value;
            app.ProfileListBox.Items = items;
            app.ProfileListBox.ItemsData = num2cell(idx);
            if ~isempty(idx) && ismember(prevValue, idx)
                app.ProfileListBox.Value = prevValue;
            elseif ~isempty(idx)
                app.ProfileListBox.Value = idx(1);
            end
            updateProfileHeader(app);
        end

        function txt = profileSubtitle(~, p)
            n = 0;
            if isfield(p, 'configs')
                n = numel(p.configs);
            end
            if n == 1
                configWord = "1 config";
            else
                configWord = sprintf("%d configs", n);
            end
            valStr = formatValueList(p.primary_vals);
            txt = sprintf('%s sweep: %s - %s', p.primary_var, valStr, configWord);
        end

        function updateProfileHeader(app)
            idx = app.ProfileListBox.Value;
            if isempty(idx) || idx < 1 || idx > numel(app.AllProfiles)
                app.ProfileTitleLabel.Text = 'No matching profiles';
                app.ProfileSubtitleLabel.Text = '';
                return;
            end
            app.ProfileTitleLabel.Text = app.AllProfileNames{idx};
            app.ProfileSubtitleLabel.Text = profileSubtitle(app, app.AllProfiles{idx});
            updateStatisticItems(app, app.AllProfiles{idx});
        end

        function updateStatisticItems(app, profile)
            % Offer only the statistics some config of this profile records. A project without
            % profile_metrics.m, or a profile it cannot read, keeps the full list.
            if isempty(app.FigureStatisticDropDown), return; end
            items = app.AllStatistics;
            if exist('profile_metrics', 'file') == 2
                try
                    keep = cellstr(profile_metrics(profile));
                    items = items(ismember(items, keep));
                catch ME
                    warning('WirelessSimulator:profileMetrics', 'profile_metrics failed (%s); listing every statistic.', ME.message);
                end
            end
            if isempty(items), items = app.AllStatistics; end

            % Keep the current choice when it is still offered, else fall back to the first entry
            prev = app.FigureStatisticDropDown.Value;
            app.FigureStatisticDropDown.Items = items;
            if ismember(prev, items)
                app.FigureStatisticDropDown.Value = prev;
            else
                app.FigureStatisticDropDown.Value = items{1};
            end
            updateFrameControls(app);
        end

        function ProfileSearchFieldValueChanging(app, event)
            applyProfileFilter(app, event.Value);
        end

        function ProfileListBoxValueChanged(app, ~)
            updateProfileHeader(app);
        end

        function ReloadProfilesButtonPushed(app, ~)
            refreshProfiles(app);
            setStatus(app, "Profiles reloaded.", false);
        end

        function ProfileDetailsButtonPushed(app, ~)
            idx = app.ProfileListBox.Value;
            if isempty(idx) || idx < 1 || idx > numel(app.AllProfiles)
                return;
            end
            name = app.AllProfileNames{idx};
            profile = app.AllProfiles{idx};
            try
                bodyText = jsonencode(profile, 'PrettyPrint', true);
            catch
                bodyText = evalc('disp(profile)');
            end

            detailFig = uifigure('Name', "Profile Details - " + name);
            detailFig.Position = [200 120 620 600];

            titleLabel = uilabel(detailFig);
            titleLabel.Position = [16 560 588 24];
            titleLabel.FontWeight = 'bold';
            titleLabel.FontSize = 14;
            titleLabel.Text = name;

            detailArea = uitextarea(detailFig);
            detailArea.Position = [16 16 588 534];
            detailArea.Editable = 'off';
            detailArea.FontName = 'Consolas';
            detailArea.Value = cellstr(splitlines(string(bodyText)));
        end

        function FrameCountsButtonPushed(app, ~)
            % Show how many frames are actually accumulated for every test
            % point of the selected profile: one ROW per primary-variable
            % value, one COLUMN per config. Read-only -- queries the results
            % table and writes nothing.
            idx = app.ProfileListBox.Value;
            if isempty(idx) || idx < 1 || idx > numel(app.AllProfiles)
                return;
            end
            name = app.AllProfileNames{idx};
            profile = app.AllProfiles{idx};

            % The GUI is launched via launch_gui.m, which only adds the
            % infrastructure folder to the path -- jsonencode_sorted and
            % mysql_load live in its "Meta Functions" subfolder, and the
            % project may have its own. Add both defensively so this button
            % works without having run a simulation first (which is what
            % normally calls sim_head and sets up the full path).
            infraDir = fileparts(mfilename('fullpath'));
            projRoot = fileparts(infraDir);
            addpath(fullfile(infraDir, 'Meta Functions'));
            if isfolder(fullfile(projRoot, 'Meta Functions'))
                addpath(fullfile(projRoot, 'Meta Functions'));
            end

            primary_var  = profile.primary_var;
            primary_vals = profile.primary_vals;
            configs      = profile.configs;
            nP = numel(primary_vals);
            nC = numel(configs);

            % FLAT CONFIGS (2026-09-21): a config measured once, at
            % profile.flat_anchor, and drawn as a horizontal line (see
            % sim_head.m's FLAT CONFIGS note). Only its anchor row is a real
            % test point; the rest of its column is shown as NaN ("-")
            % rather than 0, because 0 here means "a point that needs
            % collecting and has none", which is exactly what these are not.
            flat_cols = [];
            flat_anchor_row = [];
            if isfield(profile,'flat_configs') && ~isempty(profile.flat_configs)
                flat_cols = unique(profile.flat_configs(:)).';
                if isfield(profile,'flat_anchor') && ~isempty(profile.flat_anchor)
                    flat_anchor_row = find(primary_vals == profile.flat_anchor, 1);
                end
                if isempty(flat_anchor_row)
                    flat_anchor_row = 1;
                end
            end
            is_point = true(nP, nC);
            if ~isempty(flat_cols)
                is_point(:, flat_cols) = false;
                is_point(flat_anchor_row, flat_cols) = true;
            end

            % Column headers: prefer the profile's own legend text, since
            % that is what the reader sees on the rendered figure. Fall back
            % to the config's own overridden fields when a profile has no
            % legend (or a mismatched count -- do not assume they line up).
            colNames = cell(1,nC);
            haveLegend = isfield(profile,'legend_vec') && numel(profile.legend_vec) == nC;
            for c = 1:nC
                if haveLegend
                    colNames{c} = char(string(profile.legend_vec{c}));
                else
                    fn = fieldnames(configs{c});
                    parts = strings(1,numel(fn));
                    for k = 1:numel(fn)
                        v = configs{c}.(fn{k});
                        if isnumeric(v) && isscalar(v)
                            parts(k) = fn{k} + "=" + string(v);
                        else
                            parts(k) = string(fn{k});
                        end
                    end
                    colNames{c} = char(strjoin(parts, ", "));
                end
            end

            rowNames = cell(nP,1);
            for r = 1:nP
                rowNames{r} = char(string(primary_var) + "=" + string(primary_vals(r)));
            end

            % --- query the results table ---
            counts = nan(nP,nC);
            errMsg = '';
            try
                tgt = db_target();
                conn = store_connect(tgt);   % MySQL, or a SQLite/text primary (storage step 7b)
                cleanupConn = onCleanup(@() close_store(conn));
                % Each point's hash and whether it is a real point, from the one shared definition (item 6, 2026-10-21)
                hashes = repmat({''}, nP, nC);
                for c = 1:nC
                    for r = 1:nP
                        [~, hashes{r,c}, is_point(r,c)] = build_point_params(profile, primary_vals(r), c);
                    end
                end

                T = load_merged(conn, tgt.dbname, tgt.table, hashes(is_point), table, 30);
                if ~isempty(T)
                    allH = string(T.param_hash);
                    for c = 1:nC
                        for r = 1:nP
                            if ~is_point(r,c)
                                counts(r,c) = NaN;   % not a test point
                                continue;
                            end
                            k = find(allH == hashes{r,c}, 1);
                            if isempty(k)
                                counts(r,c) = 0;
                            else
                                counts(r,c) = T.frames_simulated(k);
                            end
                        end
                    end
                else
                    counts(:) = 0;
                    counts(~is_point) = NaN;
                end
            catch ME
                errMsg = ME.message;
            end

            % --- window ---
            f = uifigure('Name', "Frame Counts - " + name);
            f.Position = [220 140 min(1100, 260 + 130*nC) 520];

            hdr = uilabel(f);
            hdr.Position = [16 480 f.Position(3)-32 24];
            hdr.FontWeight = 'bold';
            hdr.FontSize = 14;
            hdr.Text = char(name);

            sub = uilabel(f);
            sub.Position = [16 458 f.Position(3)-32 20];
            if isempty(errMsg)
                tot = sum(counts(~isnan(counts)));
                nzero = sum(counts(is_point) == 0);
                mn = min(counts(is_point));
                if isempty(mn), mn = 0; end
                % A flat config has an anchor ONLY in the flat_anchor form.
                % In the flat_defaults form the primary variable is absent
                % from its parameter struct altogether, so there is no
                % anchor value to name -- reading profile.flat_anchor there
                % throws "Unrecognized field name". The row-index logic
                % above already handles both forms; this label has to as
                % well.
                flatTxt = '';
                if ~isempty(flat_cols)
                    if isfield(profile,'flat_anchor') && ~isempty(profile.flat_anchor)
                        flatTxt = sprintf('   |   %d flat config(s), measured once at %s=%g', ...
                            numel(flat_cols), char(string(primary_var)), profile.flat_anchor);
                    else
                        flatTxt = sprintf(['   |   %d flat config(s), measured once ' ...
                            '(independent of %s)'], ...
                            numel(flat_cols), char(string(primary_var)));
                    end
                end
                sub.Text = sprintf(['table "%s"   |   %d points   |   total %s frames   |   ' ...
                    'min %s   |   %d point(s) with no data%s'], ...
                    char(app.ResultsTableName), nnz(is_point), ...
                    char(string(tot)), char(string(mn)), nzero, flatTxt);
            else
                sub.FontColor = [0.72 0.11 0.11];
                sub.Text = ['Could not read the results table: ' errMsg];
            end

            t = uitable(f);
            t.Position = [16 16 f.Position(3)-32 434];
            t.Data = counts;
            t.RowName = rowNames;
            t.ColumnName = colNames;
            t.ColumnWidth = repmat({'fit'}, 1, nC);

            % Highlight points with nothing collected yet, so gaps are
            % obvious at a glance rather than needing to be read for.
            % Cells of a flat config that are not its anchor are greyed
            % instead -- they are NOT gaps to be filled.
            try
                s = uistyle('BackgroundColor', [1 0.92 0.92]);
                [rz, cz] = find(counts == 0 & is_point);
                if ~isempty(rz)
                    addStyle(t, s, 'cell', [rz cz]);
                end
                sflat = uistyle('BackgroundColor', [0.94 0.94 0.94]);
                [rf, cf] = find(~is_point);
                if ~isempty(rf)
                    addStyle(t, sflat, 'cell', [rf cf]);
                end
            catch
                % uistyle/addStyle unavailable on older releases - the table
                % is still perfectly usable without the highlighting.
            end
        end

        %% Error reporting

        function showErrorDialog(app, ME)
            % Full, copyable error report (message + identifier + full
            % stack trace with file/line numbers) - reuses the same
            % uifigure+uitextarea pattern as ProfileDetailsButtonPushed's
            % detail viewer, since uitextarea content (unlike a uilabel's)
            % can actually be selected and copied. Also printed to the
            % Command Window so it's captured even if this dialog is
            % closed or missed.
            report = getReport(ME, 'extended', 'hyperlinks', 'off');
            disp("===== Simulation error =====");
            disp(report);
            disp("=============================");

            detailFig = uifigure('Name', 'Simulation Error');
            detailFig.Position = [200 100 760 560];

            titleText = "Error";
            if ~isempty(ME.identifier)
                titleText = "Error: " + string(ME.identifier);
            end
            titleLabel = uilabel(detailFig);
            titleLabel.Position = [16 520 728 24];
            titleLabel.FontWeight = 'bold';
            titleLabel.FontSize = 14;
            titleLabel.FontColor = [0.72 0.11 0.11];
            titleLabel.Text = titleText;

            hintLabel = uilabel(detailFig);
            hintLabel.Position = [16 496 728 20];
            hintLabel.FontColor = [0.35 0.35 0.35];
            hintLabel.Text = 'Full report below (click, Ctrl+A, Ctrl+C to copy) - also printed to the Command Window.';

            detailArea = uitextarea(detailFig);
            detailArea.Position = [16 16 728 472];
            detailArea.Editable = 'off';
            detailArea.FontName = 'Consolas';
            detailArea.Value = cellstr(splitlines(string(report)));
        end

        %% Status / progress

        function setStatus(app, msg, isError)
            app.StatusLine1Label.Text = char(msg);
            if isError
                app.StatusLine1Label.FontColor = [0.72 0.11 0.11];
            else
                app.StatusLine1Label.FontColor = [0.15 0.15 0.15];
            end
            drawnow;
        end

        function setProgressFraction(app, frac)
            frac = max(0, min(1, frac));
            trackWidth = app.ProgressTrackPanel.Position(3);
            pos = app.ProgressFillPanel.Position;
            pos(3) = max(1, round(frac * trackWidth));
            app.ProgressFillPanel.Position = pos;
        end

        function handleProgress(app, d)
            try
                config_count = (d.primary_idx - 1) * d.num_configs + d.config_idx;
                sim_count = config_count + (d.iter - 1) * d.num_primary * d.num_configs;
                config_length = d.num_primary * d.num_configs;
                sim_length = d.num_iters * config_length;
                setProgressFraction(app, sim_count / sim_length);

                % Full parameter listing + text progress bar, in the style
                % of PVP-IPFM's own updateProgressBar.m - printed to the
                % Command Window (copyable, scrollable, not truncated by a
                % single GUI label) rather than reconstructed here; see
                % print_progress_params.m for the flexible name/unit
                % lookup ("EbN0" -> "Eb/N0 = 16 dB", etc.).
                print_progress_params(d);

                app.StatusLine1Label.Text = sprintf('Config %d/%d - %s (%s) - frame %d/%d - full parameter list in Command Window', ...
                    config_count, config_length, d.system_name, d.receiver_name, ...
                    d.current_frames, d.num_frames);
                app.StatusLine1Label.FontColor = [0.15 0.15 0.15];
                drawnow limitrate;
            catch
                % A malformed progress packet should never abort the simulation.
            end
        end

        function handleConvergence(app, iter, num_iters, current_frames, n_sufficient, n_total)
            try
                app.StatusLine2Label.Text = sprintf('Iteration %d/%d (%d frames) - %d/%d points at their frame target', ...
                    iter, num_iters, current_frames, n_sufficient, n_total);
                drawnow limitrate;
            catch
            end
        end

        %% Settings + run

        function settings = buildSettings(app)
            settings.table_name          = app.ResultsTableName;
            settings.use_parallel        = app.ParallelizationCheckBox.Value;
            settings.frames_per_iter     = app.TrialsPerIterationEditField.Value;
            settings.profile_sel         = app.ProfileListBox.Value;
            settings.dont_save           = app.DontSaveCheckBox.Value;   % exploration run: nothing saved (storage step 7a.1)
            % FRAME TARGETS (2026-10-13, replacing adaptive stopping).
            % num_frames stays the "all points" target; with the split on
            % it is the largest target so a sim_head without split
            % support still collects enough, and sim_head applies the
            % per-point rule from the frame_split fields.
            settings.frame_split           = app.FrameSplitCheckBox.Value;
            settings.frame_split_metric    = app.FrameSplitMetricDropDown.Value;
            settings.frame_split_threshold = app.FrameSplitThresholdEditField.Value;
            settings.frames_high_ber       = app.FramesHighBerEditField.Value;
            settings.frames_low_ber        = app.FramesLowBerEditField.Value;
            if settings.frame_split
                settings.num_frames = max(settings.frames_high_ber, settings.frames_low_ber);
            else
                settings.num_frames = app.NumberofTrialsEditField.Value;
            end
            settings.iteratively_render  = app.IterativelyRenderCheckBox.Value;
            settings.delete_sel          = app.DeleteSelectedConfigsCheckBox.Value;
            settings.figure_statistic    = app.FigureStatisticDropDown.Value;
            settings.vis_type            = app.VisualizationTypeDropDown.Value;
            settings.legend_loc          = app.LegendLocationDropDown.Value;
            settings.ylim_vec            = [app.YLimMinEditField.Value, app.YLimMaxEditField.Value];
            settings.progress_fcn        = @(d) handleProgress(app, d);
            settings.convergence_fcn     = @(iter, num_iters, current_frames, n_suff, n_total) ...
                handleConvergence(app, iter, num_iters, current_frames, n_suff, n_total);
        end

        function updateFrameControls(app)
            % One target for every point, or two chosen by error rate.
            %
            % RUNTIME TIMES EVERY POINT OVER THE SAME FRAME COUNT, so with a
            % Runtime statistic selected the split is unticked and locked:
            % arms timed over different numbers of frames would not be
            % compared on equal footing. Choosing a performance statistic
            % unlocks it again (left unticked).
            % The Frames card is built before the Statistic dropdown, so on
            % that first call there is no statistic to check yet.
            if ~isempty(app.FigureStatisticDropDown) && isCostStatistic(app)
                app.FrameSplitCheckBox.Value  = false;
                app.FrameSplitCheckBox.Enable = 'off';
                app.FrameSplitCheckBox.Tooltip = ['Not available with a Runtime statistic: runtime is timed ' ...
                    'over the same "All points" frame count for every point.'];
            else
                app.FrameSplitCheckBox.Enable = 'on';
                app.FrameSplitCheckBox.Tooltip = app.FrameSplitTooltip;
            end
            split = app.FrameSplitCheckBox.Value;
            onoff = {'off', 'on'};
            app.NumberofTrialsEditField.Enable      = onoff{~split + 1};
            app.NumberofTrialsEditFieldLabel.Enable = onoff{~split + 1};
            ctrls = {app.FrameSplitMetricDropDown, app.FrameSplitThresholdEditField, ...
                app.FrameSplitThresholdLabel, app.FramesHighBerEditField, ...
                app.FramesHighBerLabel, app.FramesLowBerEditField, ...
                app.FramesLowBerLabel, app.FramesUnitLabel};
            for k = 1:numel(ctrls)
                ctrls{k}.Enable = onoff{split + 1};
            end
        end

        function FrameSplitCheckBoxValueChanged(app, ~)
            updateFrameControls(app);
        end

        function FigureStatisticDropDownValueChanged(app, ~)
            updateFrameControls(app);
        end

        function tf = isCostStatistic(app)
            % A cost statistic is measured by the project's cost_head.m,
            % never read from the results table; a PAPR statistic likewise
            % by papr_head.m (it is a transmit-side measurement).
            v = string(app.FigureStatisticDropDown.Value);
            tf = startsWith(v, "Runtime:") || startsWith(v, "FLOPs:") || isPaprStatistic(app);
        end

        function tf = isPaprStatistic(app)
            % "PAPR: ..." entries go to papr_head.m instead of cost_head.m.
            tf = startsWith(string(app.FigureStatisticDropDown.Value), "PAPR:");
        end

        function runCostPipeline(app, measure)
            % measure=true times the selected profile (Simulate);
            % measure=false renders its newest saved measurement
            % (Generate Figure).
            if isPaprStatistic(app)
                runPaprPipeline(app, measure);
                return;
            end
            if exist('cost_head', 'file') ~= 2
                uialert(app.UIFigure, ['This project has no cost_head.m, so ' ...
                    'runtime cannot be measured here. Choose a performance ' ...
                    'statistic instead.'], 'Runtime not available', 'Icon', 'warning');
                return;
            end
            if measure && app.FrameSplitCheckBox.Value
                uialert(app.UIFigure, ['Runtime is timed over the "All points" ' ...
                    'frame count. Untick "Set frames by error rate", enter the ' ...
                    'frames per point to time, and press Simulate again.'], ...
                    'Frames are split by error rate', 'Icon', 'warning');
                return;
            end
            settings = buildSettings(app);
            if ~measure
                settings.num_frames  = 0;
                settings.use_parallel = false;
            else
                settings.num_frames  = app.NumberofTrialsEditField.Value;
            end
            settings.status_fcn = @(msg, frac) costStatus(app, msg, frac);
            setProgressFraction(app, 0);
            app.StatusLine2Label.Text = '';
            if measure
                setStatus(app, "Measuring runtime back to back...", false);
            else
                setStatus(app, "Rendering saved runtime measurement...", false);
            end
            try
                cost_head(settings);
                setProgressFraction(app, 1);
                setStatus(app, "Runtime figure generated.", false);
            catch ME
                setProgressFraction(app, 0);
                setStatus(app, "Error - see error dialog for full details.", true);
                showErrorDialog(app, ME);
            end
        end

        function runPaprPipeline(app, measure)
            % measure=true measures the selected profile's transmit PAPR
            % over Number of Trials frames per point (Simulate);
            % measure=false renders its newest saved measurement
            % (Generate Figure). Parallelization does not matter here.
            if exist('papr_head', 'file') ~= 2
                uialert(app.UIFigure, 'This project has no papr_head.m, so PAPR cannot be measured here.', ...
                    'PAPR not available', 'Icon', 'warning');
                return;
            end
            settings = buildSettings(app);
            settings.use_parallel = false;
            if measure
                settings.num_frames = app.NumberofTrialsEditField.Value;
            else
                settings.num_frames = 0;
            end
            settings.status_fcn = @(msg, frac) costStatus(app, msg, frac);
            setProgressFraction(app, 0);
            app.StatusLine2Label.Text = '';
            if measure
                setStatus(app, "Measuring transmit PAPR...", false);
            else
                setStatus(app, "Rendering saved PAPR measurement...", false);
            end
            try
                papr_head(settings);
                setProgressFraction(app, 1);
                setStatus(app, "PAPR figure generated.", false);
            catch ME
                setProgressFraction(app, 0);
                setStatus(app, "Error - see error dialog for full details.", true);
                showErrorDialog(app, ME);
            end
        end

        function costStatus(app, msg, frac)
            try
                app.StatusLine2Label.Text = char(msg);
                setProgressFraction(app, frac);
                drawnow limitrate;
            catch
            end
        end

        function SimulateButtonPushed(app, ~)
            clc;
            if isempty(app.ProfileListBox.Value)
                setStatus(app, "Select a profile first.", true);
                return;
            end
            if isCostStatistic(app)
                % RUNTIME MUST NOT BE MEASURED IN PARALLEL. Workers share
                % the cores being timed, so every number would include
                % the other workers' load. Stop before anything runs.
                if app.ParallelizationCheckBox.Value && ~isPaprStatistic(app)
                    uialert(app.UIFigure, ['Runtime is measured back to back in ' ...
                        'a single process. Parallel workers would compete for ' ...
                        'the cores being timed and contaminate every number. ' ...
                        'Untick Parallelization and press Simulate again.'], ...
                        'Parallelization is on', 'Icon', 'error');
                    setStatus(app, "Stopped: untick Parallelization to measure runtime.", true);
                    return;
                end
                if app.NumberofTrialsEditField.Value <= 0
                    runCostPipeline(app, false);
                else
                    runCostPipeline(app, true);
                end
                return;
            end
            % Worker swarm: detached workers do the run; this GUI only launches, shows or stops them
            if app.SwarmCheckBox.Value
                runSwarm(app);
                return;
            end
            settings = buildSettings(app);
            setProgressFraction(app, 0);
            app.StatusLine2Label.Text = '';
            setStatus(app, "Simulating...", false);
            finish_flag = false;
            stopped_on_error = false;
            while ~finish_flag && ~stopped_on_error
                try
                    finish_flag = sim_head(settings);
                catch ME
                    if app.IgnoreErrorsCheckBox.Value
                        % Opt-in resilience for long unattended runs: log
                        % the full report (Command Window) so it isn't
                        % lost, but don't block the retry loop with a
                        % modal dialog every 5 seconds.
                        disp("===== Simulation error (ignored, retrying in 5s) =====");
                        disp(getReport(ME, 'extended', 'hyperlinks', 'off'));
                        setStatus(app, "Error: " + ME.message + " (retrying in 5s - see Command Window)", true);
                        pause(5);
                    else
                        setStatus(app, "Error - stopped. See error dialog for full details.", true);
                        showErrorDialog(app, ME);
                        stopped_on_error = true;
                    end
                end
            end
            if ~stopped_on_error && settings.dont_save
                setStatus(app, "Done (exploration run: nothing was saved).", false);
            elseif ~stopped_on_error
                setStatus(app, "Done.", false);
            end

            % The run may have flagged a mirror or refreshed the Excel mirror
            refreshStorage(app);
        end

        %% Worker swarm (2026-10-26; CWS notes/swarm_NOTES.md)

        function runSwarm(app)
            % Launch a swarm of detached workers on the selected profile,
            % or, when this computer already runs one on it, show its
            % workers and offer to stop them. The workers outlive the GUI;
            % each covers the whole profile and picks the neediest point
            % every round (swarm_worker.m), so swarms on other computers
            % share the work through the merged frame counts.
            name = string(app.AllProfileNames{app.ProfileListBox.Value});
            if app.DontSaveCheckBox.Value || app.DeleteSelectedConfigsCheckBox.Value
                uialert(app.UIFigure, ['A swarm always saves and never deletes configs. Untick ' ...
                    '"Don''t save" and "Delete Selected Configs" first.'], 'Worker swarm', 'Icon', 'warning');
                return;
            end
            try
                % A swarm already running here on this profile: show it, offer Stop
                info = swarm_control("plan", name, app.SwarmWorkersEditField.Value);
                if ~isempty(info.running)
                    rows = swarm_control("status", name);
                    live = rows(rows.state == "RUNNING", :);
                    lines = compose("%s  %s  %s", live.name, live.mem, live.last_line);
                    pick = uiconfirm(app.UIFigure, sprintf('%d workers are running on this profile:\n\n%s', ...
                        height(live), strjoin(lines, newline)), 'Worker swarm running', ...
                        'Options', {'Stop swarm', 'Keep running'}, 'DefaultOption', 2, 'CancelOption', 2);
                    if pick == "Stop swarm"
                        swarm_control("stop", name);
                        setStatus(app, sprintf("Stopped %d swarm workers. Their saved frames are kept.", height(live)), false);
                    else
                        setStatus(app, sprintf("Swarm running: %d workers on this computer.", height(live)), false);
                    end
                    return;
                end

                % Target: the Frames per point card, as a normal run would use it
                opts = struct('target', app.NumberofTrialsEditField.Value);
                if app.FrameSplitCheckBox.Value
                    opts.split = struct('metric', string(app.FrameSplitMetricDropDown.Value), ...
                        'threshold', app.FrameSplitThresholdEditField.Value, ...
                        'low', app.FramesLowBerEditField.Value, 'high', app.FramesHighBerEditField.Value);
                    tgtTxt = sprintf('%d or %d frames per point by error rate', opts.split.high, opts.split.low);
                else
                    tgtTxt = sprintf('%d frames per point', opts.target);
                end

                % Confirm: workers, memory, anything else already running here
                n = app.SwarmWorkersEditField.Value;
                msg = sprintf(['Launch %d detached workers on "%s", to %s?\n\nThey keep running after the GUI ' ...
                    'or MATLAB closes. Press Simulate again with Worker swarm ticked to see them or stop them.'], ...
                    info.n_allowed, name, tgtTxt);
                if info.n_allowed < n
                    msg = msg + sprintf('\n\nOnly %d of %d fit in the %.1f GB of free memory.', info.n_allowed, n, info.free_gb);
                end
                if ~isempty(info.other)
                    msg = msg + sprintf('\n\nAlso running here: %s.', strjoin(info.other, ', '));
                end
                if info.n_allowed < 1
                    uialert(app.UIFigure, sprintf('Not enough free memory for a worker (%.1f GB free).', info.free_gb), 'Worker swarm');
                    return;
                end
                if uiconfirm(app.UIFigure, msg, 'Worker swarm', 'Options', {'Launch', 'Cancel'}, ...
                        'DefaultOption', 1, 'CancelOption', 2) ~= "Launch"
                    return;
                end

                % Launch
                setStatus(app, "Launching swarm...", false);
                res = swarm_control("start", name, n, opts);
                setStatus(app, sprintf("Swarm launched: %d workers on this computer (logs in Logs/worker_stdout).", res.n), false);
            catch ME
                setStatus(app, "Swarm error - see error dialog.", true);
                showErrorDialog(app, ME);
            end
        end

        function SwarmCheckBoxValueChanged(app, ~)
            % Simulate's label says what it will do.
            if app.SwarmCheckBox.Value
                app.SimulateButton.Text = 'Swarm';
            else
                app.SimulateButton.Text = 'Simulate';
            end
        end

        function GenerateFigureButtonPushed(app, ~)
            clc;
            if isempty(app.ProfileListBox.Value)
                setStatus(app, "Select a profile first.", true);
                return;
            end
            if isCostStatistic(app)
                runCostPipeline(app, false);
                return;
            end
            settings = buildSettings(app);
            settings.use_parallel       = false;
            settings.num_frames         = 0;
            settings.iteratively_render = false;
            settings.delete_sel         = false;
            settings.dont_save          = false;   % a figure is drawn from the stored results
            % PROGRESS BAR (added 2026-09-23). Figure generation emits no
            % progress callbacks -- sim_head is called here with num_frames=0
            % and no progress_fcn -- so the bar cannot fill incrementally the
            % way it does for Run. It is used as a completion indicator
            % instead: cleared on entry so a stale fill from an earlier Run
            % cannot be mistaken for this action's state, then filled to 100%
            % (the fill panel is already green against a grey track) only once
            % sim_head has returned successfully.
            %
            % Cleared again on the error path on purpose. Leaving a full green
            % bar behind a failed render would assert success while the status
            % line says otherwise, and the bar is the more glanceable of the
            % two.
            setProgressFraction(app, 0);
            setStatus(app, "Generating figure...", false);
            try
                sim_head(settings);
                setProgressFraction(app, 1);   % full green = figure complete
                setStatus(app, "Figure generated.", false);
            catch ME
                setProgressFraction(app, 0);
                setStatus(app, "Error - see error dialog for full details.", true);
                showErrorDialog(app, ME);
            end
        end
    end

    % App lifecycle
    methods (Access = public)

        function app = WirelessSimulator
            createComponents(app);
            registerApp(app, app.UIFigure);
            runStartupFcn(app, @startupFcn);
            if nargout == 0
                clear app;
            end
        end

        function delete(app)
            delete(app.UIFigure);
        end
    end

    methods (Access = private)
        function createComponents(app)

            % Create figure
            app.UIFigure = uifigure('Visible', 'off');
            app.UIFigure.Position = [80 60 1054 560];   % widened 940->1054 on 2026-09-18 to fit the Frame Counts button beside Details without shrinking ProfileTitleLabel (which would clip long profile names)
            app.UIFigure.Name = 'Wireless Simulator';

            %% Sidebar
            app.SidebarPanel = uipanel(app.UIFigure);
            app.SidebarPanel.BorderType = 'line';
            app.SidebarPanel.Position = [10 10 240 540];

            app.ProfileHeaderLabel = uilabel(app.SidebarPanel);
            app.ProfileHeaderLabel.FontWeight = 'bold';
            app.ProfileHeaderLabel.FontSize = 11;
            app.ProfileHeaderLabel.Position = [10 505 150 20];
            app.ProfileHeaderLabel.Text = 'PROFILE';

            app.ProfileSearchField = uieditfield(app.SidebarPanel, 'text');
            app.ProfileSearchField.Position = [10 475 220 26];
            app.ProfileSearchField.Placeholder = 'Filter profiles...';
            app.ProfileSearchField.ValueChangingFcn = createCallbackFcn(app, @ProfileSearchFieldValueChanging, true);

            app.ProfileListBox = uilistbox(app.SidebarPanel);
            app.ProfileListBox.Position = [10 50 220 415];
            app.ProfileListBox.Items = {'(loading...)'};
            app.ProfileListBox.ItemsData = {0};
            app.ProfileListBox.ValueChangedFcn = createCallbackFcn(app, @ProfileListBoxValueChanged, true);

            app.ReloadProfilesButton = uibutton(app.SidebarPanel, 'push');
            app.ReloadProfilesButton.ButtonPushedFcn = createCallbackFcn(app, @ReloadProfilesButtonPushed, true);
            app.ReloadProfilesButton.Position = [10 10 220 30];
            app.ReloadProfilesButton.Text = 'Reload Profiles';

            %% Content header
            app.ProfileTitleLabel = uilabel(app.UIFigure);
            app.ProfileTitleLabel.FontWeight = 'bold';
            app.ProfileTitleLabel.FontSize = 15;
            app.ProfileTitleLabel.Position = [266 484 550 24];
            app.ProfileTitleLabel.Text = 'No profile selected';

            app.ProfileDetailsButton = uibutton(app.UIFigure, 'push');
            app.ProfileDetailsButton.ButtonPushedFcn = createCallbackFcn(app, @ProfileDetailsButtonPushed, true);
            app.ProfileDetailsButton.Position = [826 485 94 22];
            app.ProfileDetailsButton.Text = 'Details';
            app.ProfileDetailsButton.Tooltip = 'Open the full profile definition (parameters, configs, plot settings) in a new window.';

            % Frame Counts (2026-09-18): sits immediately right of Details.
            app.FrameCountsButton = uibutton(app.UIFigure, 'push');
            app.FrameCountsButton.ButtonPushedFcn = createCallbackFcn(app, @FrameCountsButtonPushed, true);
            app.FrameCountsButton.Position = [940 485 94 22];
            app.FrameCountsButton.Text = 'Frames';
            app.FrameCountsButton.Tooltip = 'Show how many frames are accumulated for every test point of this profile (rows = primary variable sweep, columns = configs).';

            app.ProfileSubtitleLabel = uilabel(app.UIFigure);
            app.ProfileSubtitleLabel.FontColor = [0.45 0.45 0.45];
            app.ProfileSubtitleLabel.Position = [266 460 778 20];
            app.ProfileSubtitleLabel.Text = '';

            %% Run card
            app.RunPanel = uipanel(app.UIFigure);
            app.RunPanel.Title = 'RUN';
            app.RunPanel.Position = [266 296 320 150];

            % The per-point frame target lives in the FRAMES PER POINT card
            % below (2026-10-13); this card keeps only how often to save.
            app.TrialsPerIterationEditFieldLabel = uilabel(app.RunPanel);
            app.TrialsPerIterationEditFieldLabel.HorizontalAlignment = 'right';
            app.TrialsPerIterationEditFieldLabel.Position = [8 96 224 20];
            app.TrialsPerIterationEditFieldLabel.Text = 'Frames between database saves';

            app.TrialsPerIterationEditField = uieditfield(app.RunPanel, 'numeric');
            app.TrialsPerIterationEditField.Position = [236 96 68 22];
            app.TrialsPerIterationEditField.Limits = [1 Inf];
            app.TrialsPerIterationEditField.RoundFractionalValues = 'on';
            app.TrialsPerIterationEditField.Value = 10;
            app.TrialsPerIterationEditField.Tooltip = ['Frames each point simulates before its results are written to the database ' ...
                '(the figure also refreshes then). Smaller saves more often and loses less if a run stops; ' ...
                'larger makes fewer database writes. It does not change how many frames a point gets in total.'];

            app.ParallelizationCheckBox = uicheckbox(app.RunPanel);
            app.ParallelizationCheckBox.Text = 'Parallelization';
            app.ParallelizationCheckBox.Position = [8 68 140 22];
            app.ParallelizationCheckBox.Value = false;

            app.IgnoreErrorsCheckBox = uicheckbox(app.RunPanel);
            app.IgnoreErrorsCheckBox.Text = 'Ignore Errors';
            app.IgnoreErrorsCheckBox.Position = [160 68 140 22];
            app.IgnoreErrorsCheckBox.Value = false;
            app.IgnoreErrorsCheckBox.Tooltip = 'If checked, automatically retry (after 5s) instead of stopping when a simulation errors out - full error details still go to the Command Window, but no dialog pops up each retry. Off by default so errors stop the run and show a full, copyable error dialog immediately (recommended while debugging).';

            app.IterativelyRenderCheckBox = uicheckbox(app.RunPanel);
            app.IterativelyRenderCheckBox.Text = 'Iteratively Render';
            app.IterativelyRenderCheckBox.Position = [8 40 150 22];
            app.IterativelyRenderCheckBox.Value = false;
            app.IterativelyRenderCheckBox.Tooltip = 'Redraw the figure after every batch of frames instead of only at the end.';

            app.DeleteSelectedConfigsCheckBox = uicheckbox(app.RunPanel);
            app.DeleteSelectedConfigsCheckBox.Text = 'Delete Selected Configs';
            app.DeleteSelectedConfigsCheckBox.Position = [8 12 150 22];
            app.DeleteSelectedConfigsCheckBox.Value = false;
            app.DeleteSelectedConfigsCheckBox.Tooltip = 'Erase and re-simulate any configs flagged in the profile''s delete_configs list.';

            % Exploration run: simulate and render, write nothing to any store (storage step 7a.1)
            app.DontSaveCheckBox = uicheckbox(app.RunPanel);
            app.DontSaveCheckBox.Text = 'Don''t save (exploration)';
            app.DontSaveCheckBox.Position = [160 40 156 22];
            app.DontSaveCheckBox.Value = false;
            app.DontSaveCheckBox.Tooltip = ['Simulate and draw the figure from this run''s frames only, and save nothing: ' ...
                'no results store, mirror, Excel or frame log. Can''t be combined with Delete Selected Configs.'];

            % Worker swarm (2026-10-26): Simulate launches detached workers instead; only where the project has swarm_control.m
            app.SwarmCheckBox = uicheckbox(app.RunPanel);
            app.SwarmCheckBox.Text = 'Worker swarm';
            app.SwarmCheckBox.Position = [160 12 100 22];
            app.SwarmCheckBox.Value = false;
            app.SwarmCheckBox.ValueChangedFcn = createCallbackFcn(app, @SwarmCheckBoxValueChanged, true);
            app.SwarmCheckBox.Tooltip = ['Simulate launches this many independent workers on this computer instead of running here. ' ...
                'They keep running after the GUI or MATLAB closes, each always takes the point with the fewest frames ' ...
                '(counted over every computer), and they stop at the Frames per point target. ' ...
                'Simulate again with this ticked to see or stop them.'];

            app.SwarmWorkersEditField = uieditfield(app.RunPanel, 'numeric');
            app.SwarmWorkersEditField.Position = [262 12 42 22];
            app.SwarmWorkersEditField.Limits = [1 8];
            app.SwarmWorkersEditField.RoundFractionalValues = 'on';
            app.SwarmWorkersEditField.Value = 4;
            app.SwarmWorkersEditField.Tooltip = 'Workers in the swarm on this computer (each needs about 2.5 GB of memory).';
            if exist('swarm_control', 'file') ~= 2
                app.SwarmCheckBox.Enable = 'off';
                app.SwarmWorkersEditField.Enable = 'off';
                app.SwarmCheckBox.Tooltip = 'This project has no swarm_control.m, so worker swarms are not available here.';
            end

            %% Storage card
            app.StoragePanel = uipanel(app.UIFigure);
            app.StoragePanel.Title = 'STORAGE';
            app.StoragePanel.Position = [606 296 438 158];   % widened 324->438 and 8 px taller for the store table (storage step 7a)

            % This computer's stores: primary first, then mirrors; unticked rows are kinds it could add
            app.StorageTable = uitable(app.StoragePanel);
            app.StorageTable.Position = [8 30 422 106];
            app.StorageTable.ColumnName = {'Use', '#', 'Kind', 'Location', 'Status'};
            app.StorageTable.ColumnWidth = {36, 26, 44, 146, 'auto'};
            app.StorageTable.ColumnEditable = [true true false false false];
            app.StorageTable.RowName = {};
            app.StorageTable.FontSize = 9;
            app.StorageTable.CellEditCallback = createCallbackFcn(app, @StorageTableCellEdit, true);
            app.StorageTable.Tooltip = ['Where this computer keeps its results. Row 1 is the primary; ticked rows below it are ' ...
                'mirrors, written with every batch (Excel: at the end of each run). Other computers read the first usable one.'];

            % Save the list, refresh Excel, re-read the status
            app.StorageApplyButton = uibutton(app.StoragePanel, 'push');
            app.StorageApplyButton.Position = [8 4 80 22];
            app.StorageApplyButton.Text = 'Apply';
            app.StorageApplyButton.ButtonPushedFcn = createCallbackFcn(app, @StorageApplyButtonPushed, true);

            app.StorageRefreshExcelButton = uibutton(app.StoragePanel, 'push');
            app.StorageRefreshExcelButton.Position = [96 4 100 22];
            app.StorageRefreshExcelButton.Text = 'Refresh Excel';
            app.StorageRefreshExcelButton.ButtonPushedFcn = createCallbackFcn(app, @StorageRefreshExcelButtonPushed, true);

            app.StorageReloadButton = uibutton(app.StoragePanel, 'push');
            app.StorageReloadButton.Position = [204 4 70 22];
            app.StorageReloadButton.Text = 'Reload';
            app.StorageReloadButton.ButtonPushedFcn = @(~, ~) refreshStorage(app);

            %% Frames per point card (replaced ADAPTIVE STOPPING, 2026-10-13)
            % Adaptive stopping was retired: switching it on wiped
            % metrics_aux on every row of the shared table before a run.
            % Points now run to a frame target, either one number for every
            % point or two numbers chosen by each point's error rate, which
            % sim_head re-judges after every save.
            app.ConvergencePanel = uipanel(app.UIFigure);
            app.ConvergencePanel.Title = 'FRAMES PER POINT';
            app.ConvergencePanel.Position = [266 126 320 150];

            app.FrameSplitCheckBox = uicheckbox(app.ConvergencePanel);
            app.FrameSplitCheckBox.Text = 'Set frames by error rate';
            app.FrameSplitCheckBox.Position = [8 96 190 22];
            app.FrameSplitCheckBox.Value = false;
            app.FrameSplitCheckBox.ValueChangedFcn = createCallbackFcn(app, @FrameSplitCheckBoxValueChanged, true);
            app.FrameSplitCheckBox.Tooltip = app.FrameSplitTooltip;

            app.FrameSplitMetricDropDown = uidropdown(app.ConvergencePanel);
            app.FrameSplitMetricDropDown.Position = [214 96 98 22];
            app.FrameSplitMetricDropDown.Items = {'BER', 'BER_info'};
            app.FrameSplitMetricDropDown.Value = 'BER';
            app.FrameSplitMetricDropDown.Tooltip = ['Which error rate decides. BER is the raw (uncoded) rate; BER_info is the ' ...
                'rate after LDPC decoding. For coded profiles raw BER stays near 2e-2 everywhere, so use BER_info.'];

            app.NumberofTrialsEditFieldLabel = uilabel(app.ConvergencePanel);
            app.NumberofTrialsEditFieldLabel.HorizontalAlignment = 'right';
            app.NumberofTrialsEditFieldLabel.Position = [8 68 120 20];
            app.NumberofTrialsEditFieldLabel.Text = 'All points';

            app.NumberofTrialsEditField = uieditfield(app.ConvergencePanel, 'numeric');
            app.NumberofTrialsEditField.Position = [132 68 80 22];
            app.NumberofTrialsEditField.Limits = [0 Inf];
            app.NumberofTrialsEditField.RoundFractionalValues = 'on';
            app.NumberofTrialsEditField.Value = 2000;
            app.NumberofTrialsEditField.Tooltip = ['Frames every point is simulated to. 0 = skip simulating and only render a figure. ' ...
                'With a Runtime statistic selected, this is the number of timed frames per point.'];

            app.FrameSplitThresholdLabel = uilabel(app.ConvergencePanel);
            app.FrameSplitThresholdLabel.HorizontalAlignment = 'right';
            app.FrameSplitThresholdLabel.Position = [8 40 120 20];
            app.FrameSplitThresholdLabel.Text = 'Error-rate threshold';

            app.FrameSplitThresholdEditField = uieditfield(app.ConvergencePanel, 'numeric');
            app.FrameSplitThresholdEditField.Position = [132 40 80 22];
            app.FrameSplitThresholdEditField.Limits = [0 1];
            app.FrameSplitThresholdEditField.LowerLimitInclusive = 'off';
            app.FrameSplitThresholdEditField.ValueDisplayFormat = '%.3g';
            app.FrameSplitThresholdEditField.Value = 1e-3;
            app.FrameSplitThresholdEditField.Tooltip = 'Points at or above this error rate get the first count below; points under it get the second.';

            app.FramesHighBerLabel = uilabel(app.ConvergencePanel);
            app.FramesHighBerLabel.HorizontalAlignment = 'right';
            app.FramesHighBerLabel.Position = [8 12 52 20];
            app.FramesHighBerLabel.Text = 'At/above';

            app.FramesHighBerEditField = uieditfield(app.ConvergencePanel, 'numeric');
            app.FramesHighBerEditField.Position = [64 12 64 22];
            app.FramesHighBerEditField.Limits = [1 Inf];
            app.FramesHighBerEditField.RoundFractionalValues = 'on';
            app.FramesHighBerEditField.Value = 2000;
            app.FramesHighBerEditField.Tooltip = 'Frames for a point whose error rate is at or above the threshold.';

            app.FramesLowBerLabel = uilabel(app.ConvergencePanel);
            app.FramesLowBerLabel.HorizontalAlignment = 'right';
            app.FramesLowBerLabel.Position = [132 12 44 20];
            app.FramesLowBerLabel.Text = 'Below';

            app.FramesLowBerEditField = uieditfield(app.ConvergencePanel, 'numeric');
            app.FramesLowBerEditField.Position = [180 12 64 22];
            app.FramesLowBerEditField.Limits = [1 Inf];
            app.FramesLowBerEditField.RoundFractionalValues = 'on';
            app.FramesLowBerEditField.Value = 5000;
            app.FramesLowBerEditField.Tooltip = 'Frames for a point whose error rate is below the threshold.';

            app.FramesUnitLabel = uilabel(app.ConvergencePanel);
            app.FramesUnitLabel.Position = [250 12 60 20];
            app.FramesUnitLabel.Text = 'frames';

            updateFrameControls(app);

            %% Output card
            app.OutputPanel = uipanel(app.UIFigure);
            app.OutputPanel.Title = 'OUTPUT';
            app.OutputPanel.Position = [606 126 324 150];

            app.FigureStatisticDropDownLabel = uilabel(app.OutputPanel);
            app.FigureStatisticDropDownLabel.HorizontalAlignment = 'right';
            app.FigureStatisticDropDownLabel.Position = [8 96 90 20];
            app.FigureStatisticDropDownLabel.Text = 'Statistic';

            app.FigureStatisticDropDown = uidropdown(app.OutputPanel);
            app.FigureStatisticDropDown.Position = [102 96 140 22];
            % Thr_coded / Thr_coded_cw added 2026-10-05. 'Thr' is the UNCODED
            % metric and is identically 0 for any scheme whose raw BER
            % exceeds roughly 1e-4 at this frame size (its (1-FER) factor
            % saturates), so it cannot show a coded result at all. The two
            % coded metrics count information bits delivered after
            % decoding: Thr_coded requires every codeword in the frame to
            % be correct, Thr_coded_cw credits each correct codeword and so
            % still discriminates near FER = 1. Also exposing BER_info,
            % CWER, FER_info and LDPC_conv, which the coded profiles write
            % but the GUI had no way to plot.
            % TIMING (2026-10-13). t_RXfull, t_RXiter, t_RXcpufull,
            % t_RXcpuiter, t_ESTcpufull and t_ESTcpuiter are no longer
            % offered. They are read from the results table, where frames
            % from different machines are averaged together, parfor workers
            % contend for cores, and cputime counts every BLAS thread, so
            % they cannot rank two methods by cost. The "Runtime: ..."
            % entries instead run the project's cost_head.m, which times
            % the stages back to back in this one process (see
            % isCostStatistic and runCostPipeline below). "FLOPs: ..."
            % entries will join them when that pipeline exists.
            app.FigureStatisticDropDown.Items = app.AllStatistics;
            app.FigureStatisticDropDown.Value = 'BER';
            app.FigureStatisticDropDown.ValueChangedFcn = createCallbackFcn(app, @FigureStatisticDropDownValueChanged, true);
            app.FigureStatisticDropDown.Tooltip = 'Which metric to plot. Since 2026-10-07 this is the only source - profiles no longer carry a data_type. Runtime entries are measured back to back by cost_head.m (Simulate times Number of Trials frames per point, Parallelization must be off; Generate Figure shows the newest saved measurement). PAPR entries are the transmit waveform''s PAPR, measured by papr_head.m (Simulate measures Number of Trials frames per point; Generate Figure shows the newest saved measurement).';

            app.VisualizationTypeDropDownLabel = uilabel(app.OutputPanel);
            app.VisualizationTypeDropDownLabel.HorizontalAlignment = 'right';
            app.VisualizationTypeDropDownLabel.Position = [8 70 90 20];
            app.VisualizationTypeDropDownLabel.Text = 'Visualization';

            app.VisualizationTypeDropDown = uidropdown(app.OutputPanel);
            app.VisualizationTypeDropDown.Position = [102 70 140 22];
            app.VisualizationTypeDropDown.Items = {'figure', 'table'};
            app.VisualizationTypeDropDown.Value = 'figure';
            app.VisualizationTypeDropDown.Tooltip = 'How to render the selected profile. Moved here from the profile itself on 2026-10-07.';

            app.LegendLocationDropDownLabel = uilabel(app.OutputPanel);
            app.LegendLocationDropDownLabel.HorizontalAlignment = 'right';
            app.LegendLocationDropDownLabel.Position = [8 44 90 20];
            app.LegendLocationDropDownLabel.Text = 'Legend';

            app.LegendLocationDropDown = uidropdown(app.OutputPanel);
            app.LegendLocationDropDown.Position = [102 44 140 22];
            app.LegendLocationDropDown.Items = {'northeast', 'northwest', 'southeast', 'southwest'};
            app.LegendLocationDropDown.Value = 'southeast';
            app.LegendLocationDropDown.Tooltip = 'Legend corner. Overrides the per-metric default in gen_figure.';

            app.YLimitsLabel = uilabel(app.OutputPanel);
            app.YLimitsLabel.HorizontalAlignment = 'right';
            app.YLimitsLabel.Position = [8 18 90 20];
            app.YLimitsLabel.Text = 'y-Axis min/max';

            % Leaving max <= min means AUTO: gen_figure then uses its own
            % per-metric default, which for every throughput metric is
            % [0 log2(max(M_ary))]. Both zero (the default) is therefore
            % "let the figure decide", not "an empty axis".
            app.YLimMinEditField = uieditfield(app.OutputPanel, 'numeric');
            app.YLimMinEditField.Position = [102 18 65 22];
            app.YLimMinEditField.Value = 0;
            app.YLimMinEditField.Tooltip = 'Lower y limit. If max <= min, the axis is chosen automatically.';

            app.YLimMaxEditField = uieditfield(app.OutputPanel, 'numeric');
            app.YLimMaxEditField.Position = [177 18 65 22];
            app.YLimMaxEditField.Value = 0;
            app.YLimMaxEditField.Tooltip = 'Upper y limit. If max <= min, the axis is chosen automatically.';

            %% Status strip
            app.ProgressTrackPanel = uipanel(app.UIFigure);
            app.ProgressTrackPanel.BorderType = 'line';
            app.ProgressTrackPanel.BackgroundColor = [0.87 0.87 0.87];
            app.ProgressTrackPanel.Position = [266 68 150 20];

            app.ProgressFillPanel = uipanel(app.ProgressTrackPanel);
            app.ProgressFillPanel.BorderType = 'none';
            app.ProgressFillPanel.BackgroundColor = [0.16 0.63 0.27];
            app.ProgressFillPanel.Position = [0 0 1 20];

            app.StatusLine1Label = uilabel(app.UIFigure);
            app.StatusLine1Label.Position = [426 68 618 22];
            app.StatusLine1Label.Text = 'Ready.';

            app.StatusLine2Label = uilabel(app.UIFigure);
            app.StatusLine2Label.Position = [266 42 778 18];
            app.StatusLine2Label.FontColor = [0.45 0.45 0.45];
            app.StatusLine2Label.FontSize = 11;
            app.StatusLine2Label.Text = '';

            %% Action buttons
            app.GenerateFigureButton = uibutton(app.UIFigure, 'push');
            app.GenerateFigureButton.ButtonPushedFcn = createCallbackFcn(app, @GenerateFigureButtonPushed, true);
            app.GenerateFigureButton.Position = [606 12 150 34];
            app.GenerateFigureButton.Text = 'Generate Figure';

            app.SimulateButton = uibutton(app.UIFigure, 'push');
            app.SimulateButton.ButtonPushedFcn = createCallbackFcn(app, @SimulateButtonPushed, true);
            app.SimulateButton.Position = [766 12 164 34];
            app.SimulateButton.Text = 'Simulate';
            app.SimulateButton.FontWeight = 'bold';

            % Show figure after all components created
            app.UIFigure.Visible = 'on';
        end
    end
end

function close_store(c)
% Close a store handle: a MySQL or SQLite connection; a text store is a plain struct.
if ~isstruct(c), close(c); end
end

function s = formatValueList(vals)
vals = vals(:)';
if isempty(vals)
    s = '(none)';
elseif isnumeric(vals) && numel(vals) <= 5
    s = char(strjoin(compose('%g', vals), ', '));
elseif isnumeric(vals)
    s = char(sprintf('%g, %g, ... %g (%d pts)', vals(1), vals(2), vals(end), numel(vals)));
else
    s = char(strjoin(string(vals), ', '));
end
end
