    const setupBox = document.getElementById('adminSetupForm');
    const adminContent = document.getElementById('adminContent');
    let cachedRooms = [];
    let cachedGuestTypes = [];
    let activeTab = 'overview';

    const PERMISSION_LABELS = {
      uploadPhotos: 'Upload photos',
      deleteOwnPhotos: 'Delete own photos',
      viewPhotoGallery: 'View photo gallery',
      smartHomeControls: 'Smart Home controls',
      linkDevice: 'Link device',
      extendStay: 'Extend stay (future guest self-service)',
      selectStayLength: 'Select stay length at registration',
      selectEventAtRegistration: 'Show event picker at registration',
      tagPhotosToEvent: 'Tag photos to event on upload',
      createEventNames: 'Create new event names',
      viewWelcomeHub: 'View welcome hub',
      signOut: 'Show sign-out control',
      leaveGuestNote: 'Leave a text note for hosts'
    };

    const OVERNIGHT_ONLY_PERMISSIONS = new Set(['selectStayLength', 'extendStay']);
    const DAY_ONLY_SETTINGS = ['guestTypeDefaultDayHours'];

    function authFetch(url, options = {}) {
      const headers = new Headers(options.headers || {});
      headers.set('X-Admin-UI', '1');
      return fetch(url, { credentials: 'same-origin', ...options, headers });
    }

    function internetLabel(internet) {
      const net = internet || {};
      if (!net.linked) return 'Internet: no phone linked from the hotspot';
      if (net.state === 'authorized') {
        const until = net.expiresAt ? ` until ${new Date(net.expiresAt).toLocaleString()}` : '';
        return `Internet: on${until}`;
      }
      if (net.state === 'unauthorized') return 'Internet: off';
      if (net.state === 'not-configured') return 'Internet: UniFi connection is not saved';
      if (net.state === 'not-seen') return 'Internet: phone is not on the guest network';
      return 'Internet: status unavailable';
    }

    function escapeHtml(text) {
      return String(text ?? '')
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
    }

    function dashboardAnchor(url) {
      if (!url) return escapeHtml('No URL');
      try {
        const parsed = new URL(url);
        if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
          return escapeHtml(url);
        }
        const safe = escapeHtml(parsed.toString());
        return `<a href="${safe}" target="_blank" rel="noopener noreferrer">${safe}</a>`;
      } catch {
        return escapeHtml(url);
      }
    }

    function statusBadge(ok, label) {
      const text = ok ? (label || 'OK') : (label || 'Needs attention');
      const tone = ok ? 'admin-status-ok' : 'admin-status-bad';
      return `<span class="${tone}">${escapeHtml(text)}</span>`;
    }

    const TAB_LOADERS = {
      overview: () => loadDeploymentStatus(false),
      rooms: () => { loadRooms(); loadBackground(); },
      guests: () => { loadGuestTypesForAdmin(); loadGuestSessions(); loadGuestNotes(); loadGuests(); loadSessions(); },
      guesttypes: () => loadGuestTypesAdmin(),
      events: () => loadEventsAdmin(),
      storage: () => { loadUploadPath(); loadPhotos(); },
      settings: () => { loadAdminAccountInfo(); loadPortalUrl(); loadUnifi(); loadExpiration(); }
    };

    function switchTab(tabId) {
      activeTab = tabId;
      document.querySelectorAll('.admin-tab').forEach(tab => {
        const selected = tab.dataset.tab === tabId;
        tab.classList.toggle('active', selected);
        tab.setAttribute('aria-selected', selected ? 'true' : 'false');
      });
      document.querySelectorAll('.admin-panel').forEach(panel => {
        panel.classList.toggle('active', panel.dataset.panel === tabId);
      });
      TAB_LOADERS[tabId]?.();
    }

    document.querySelectorAll('.admin-tab').forEach(tab => {
      tab.addEventListener('click', () => switchTab(tab.dataset.tab));
    });

    async function checkSetupRequired() {
      try {
        const res = await fetch('/admin-api/setup-required');
        const data = await res.json();
        return data.setupRequired;
      } catch {
        return false;
      }
    }

    async function initAdmin() {
      const needsSetup = await checkSetupRequired();
      const loginBox = document.getElementById('adminLoginForm');
      if (needsSetup) {
        setupBox.hidden = false;
        loginBox.hidden = true;
        adminContent.hidden = true;
        return;
      }
      setupBox.hidden = true;
      const me = await authFetch('/admin-api/me');
      if (!me.ok) {
        loginBox.hidden = false;
        adminContent.hidden = true;
        return;
      }
      loginBox.hidden = true;
      adminContent.hidden = false;
      switchTab('overview');
    }

    document.getElementById('loginForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const error = document.getElementById('loginError');
      error.hidden = true;
      const res = await authFetch('/admin-api/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          username: document.getElementById('loginUser').value.trim(),
          password: document.getElementById('loginPass').value
        })
      });
      if (!res.ok) {
        error.textContent = res.status === 429
          ? 'Too many sign-in attempts. Wait a few minutes.'
          : 'Those sign-in details were not accepted.';
        error.hidden = false;
        return;
      }
      document.getElementById('loginPass').value = '';
      initAdmin();
    });

    document.getElementById('adminSignOut')?.addEventListener('click', async () => {
      await authFetch('/admin-api/logout', { method: 'POST' });
      initAdmin();
    });

    document.getElementById('setupForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const username = document.getElementById('setupUser').value;
      const password = document.getElementById('setupPass').value;
      const confirm = document.getElementById('setupPassConfirm').value;
      if (password !== confirm) {
        alert('Passwords do not match');
        return;
      }
      try {
        const res = await fetch('/admin-api/setup', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            username,
            password,
            setupToken: (document.getElementById('setupToken')?.value || '').trim()
          })
        });
        if (res.ok) {
          const data = await res.json().catch(() => ({}));
          const savedUsername = data.username || username;
          alert(`Admin account created for "${savedUsername}". The page will reload so you can sign in.`);
          location.reload();
        } else {
          alert('Setup failed: ' + await res.text());
        }
      } catch (err) {
        alert('Setup failed: ' + err.message);
      }
    });

    async function loadGuestTypesForAdmin() {
      try {
        const res = await authFetch('/admin-api/guest-types');
        if (!res.ok) return;
        cachedGuestTypes = await res.json();
        const select = document.getElementById('adminGuestType');
        if (!select) return;
        select.innerHTML = '';
        const enabledTypes = cachedGuestTypes.filter(type => type.enabled);
        enabledTypes.forEach(type => {
          const option = document.createElement('option');
          option.value = type.id;
          option.textContent = type.name;
          select.appendChild(option);
        });
        updateAdminRegistrationFields();
        await populateAdminEventSelect();
      } catch (err) {
        console.error('Failed to load guest types:', err);
      }
    }

    async function populateAdminEventSelect() {
      try {
        const res = await authFetch('/admin-api/events');
        if (!res.ok) return;
        const adminEvents = await res.json();
        const select = document.getElementById('adminGuestEventSelect');
        if (!select) return;
        const previous = select.value;
        const requireEvent = Boolean(getSelectedAdminGuestType()?.requiresEvent);
        select.innerHTML = requireEvent
          ? '<option value="">Select an event...</option>'
          : '<option value="">No event (just visiting)</option>';
        adminEvents.forEach(event => {
          const option = document.createElement('option');
          option.value = event.id;
          option.textContent = event.name;
          select.appendChild(option);
        });
        const newOption = document.createElement('option');
        newOption.value = '__new__';
        newOption.textContent = '+ Add new event...';
        select.appendChild(newOption);
        if (previous && [...select.options].some(option => option.value === previous)) {
          select.value = previous;
        }
        document.getElementById('adminEventNewField').hidden = select.value !== '__new__';
      } catch (err) {
        console.error('Failed to load admin events:', err);
      }
    }

    function getAdminRegistrationEventName() {
      const select = document.getElementById('adminGuestEventSelect');
      if (!select || select.closest('#adminEventField')?.hidden) {
        return '';
      }
      if (select.value === '__new__') {
        return document.getElementById('adminGuestEvent').value.trim();
      }
      if (select.value) {
        return select.options[select.selectedIndex].textContent.trim();
      }
      return '';
    }

    async function loadEventsAdmin() {
      try {
        const res = await authFetch('/admin-api/events');
        if (!res.ok) return;
        const adminEvents = await res.json();
        const container = document.getElementById('eventList');
        container.innerHTML = '';
        if (adminEvents.length === 0) {
          container.innerHTML = '<p class="admin-muted">No events yet. Add one below so guests can select it during registration.</p>';
        } else {
          adminEvents.forEach(event => {
            const div = document.createElement('div');
            div.className = 'admin-item admin-event-item';
            div.innerHTML = `<strong>${escapeHtml(event.name)}</strong><br><small class="admin-muted">Created ${escapeHtml(new Date(event.createdAt).toLocaleString())} · ${escapeHtml(event.createdBy || 'unknown')} · ${event.uploadFileCount || 0} upload(s)</small>`;

            const actions = document.createElement('div');
            actions.className = 'admin-event-actions';

            const editBtn = document.createElement('button');
            editBtn.textContent = 'Rename';
            editBtn.className = 'btn-secondary';
            editBtn.onclick = () => editEvent(event);

            const mergeBtn = document.createElement('button');
            mergeBtn.textContent = 'Merge';
            mergeBtn.className = 'btn-secondary';
            mergeBtn.onclick = () => openEventMergeDialog(event, adminEvents);

            const deleteBtn = document.createElement('button');
            deleteBtn.textContent = 'Delete';
            deleteBtn.className = 'btn-danger-inline';
            deleteBtn.onclick = async () => {
              if (!confirm(`Delete event "${event.name}"?`)) return;
              const delRes = await authFetch(`/admin-api/events/${encodeURIComponent(event.id)}`, { method: 'DELETE' });
              if (delRes.ok) loadEventsAdmin();
              else alert('Delete failed: ' + await delRes.text());
            };

            actions.appendChild(editBtn);
            if (adminEvents.length > 1) {
              actions.appendChild(mergeBtn);
            }
            actions.appendChild(deleteBtn);
            div.appendChild(actions);
            container.appendChild(div);
          });
        }
        if (!document.getElementById('eventEditId').value) {
          resetEventForm();
        }
        await populateAdminEventSelect();
      } catch (err) {
        console.error('Failed to load events:', err);
      }
    }

    let pendingEventMerge = null;

    function closeEventMergeDialog() {
      pendingEventMerge = null;
      document.getElementById('eventMergeDialog').hidden = true;
      document.getElementById('eventMergeTargetSelect').innerHTML = '';
    }

    function openEventMergeDialog(sourceEvent, allEvents) {
      const others = allEvents.filter(event => event.id !== sourceEvent.id);
      if (others.length === 0) {
        alert('Create another event before merging.');
        return;
      }
      pendingEventMerge = sourceEvent;
      document.getElementById('eventMergeSourceText').textContent =
        `Photos tagged to "${sourceEvent.name}" will move to the selected event. "${sourceEvent.name}" will be removed.`;
      const select = document.getElementById('eventMergeTargetSelect');
      select.innerHTML = '';
      others.forEach(event => {
        const opt = document.createElement('option');
        opt.value = event.id;
        opt.textContent = event.name;
        select.appendChild(opt);
      });
      document.getElementById('eventMergeDialog').hidden = false;
    }

    document.getElementById('eventMergeCancelBtn')?.addEventListener('click', closeEventMergeDialog);
    document.getElementById('eventMergeConfirmBtn')?.addEventListener('click', async () => {
      if (!pendingEventMerge) return;
      const targetId = document.getElementById('eventMergeTargetSelect').value;
      const targetName = document.getElementById('eventMergeTargetSelect').selectedOptions[0]?.textContent || 'selected event';
      if (!targetId) {
        alert('Choose an event to merge into.');
        return;
      }
      if (!confirm(`Merge "${pendingEventMerge.name}" into "${targetName}"? This cannot be undone.`)) {
        return;
      }
      const sourceEvent = pendingEventMerge;
      closeEventMergeDialog();
      const res = await authFetch(`/admin-api/events/${encodeURIComponent(sourceEvent.id)}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ mergeIntoId: targetId })
      });
      if (res.ok) {
        loadEventsAdmin();
      } else {
        alert('Merge failed: ' + await res.text());
      }
    });

    function resetEventForm() {
      document.getElementById('eventEditId').value = '';
      document.getElementById('eventFormTitle').textContent = 'Add Event';
      document.getElementById('eventNameInput').value = '';
      document.getElementById('eventSaveBtn').textContent = 'Save Event';
    }

    function editEvent(event) {
      document.getElementById('eventEditId').value = event.id;
      document.getElementById('eventFormTitle').textContent = 'Rename Event';
      document.getElementById('eventNameInput').value = event.name;
      document.getElementById('eventSaveBtn').textContent = 'Save Changes';
    }

    document.getElementById('eventCancelBtn')?.addEventListener('click', resetEventForm);
    document.getElementById('eventForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const editId = document.getElementById('eventEditId').value;
      const name = document.getElementById('eventNameInput').value.trim();
      const url = editId ? `/admin-api/events/${encodeURIComponent(editId)}` : '/admin-api/events';
      const method = editId ? 'PATCH' : 'POST';
      const res = await authFetch(url, {
        method,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name })
      });
      if (res.ok) {
        resetEventForm();
        loadEventsAdmin();
      } else {
        alert('Failed to save event: ' + await res.text());
      }
    });
    document.getElementById('adminGuestEventSelect')?.addEventListener('change', () => {
      const select = document.getElementById('adminGuestEventSelect');
      document.getElementById('adminEventNewField').hidden = select.value !== '__new__';
    });

    function getSelectedAdminGuestType() {
      const id = document.getElementById('adminGuestType')?.value;
      return cachedGuestTypes.find(type => type.id === id) || null;
    }

    function updateAdminRegistrationFields() {
      const type = getSelectedAdminGuestType();
      const roomField = document.getElementById('adminRoomField');
      const stayField = document.getElementById('adminStayDaysField');
      const eventField = document.getElementById('adminEventField');
      const roomSelect = document.getElementById('adminGuestRoom');
      const stayInput = document.getElementById('adminGuestStayDays');
      const eventSelect = document.getElementById('adminGuestEventSelect');
      if (!type) return;

      roomField.hidden = !type.requiresRoom;
      roomSelect.required = Boolean(type.requiresRoom);
      stayField.hidden = !type.permissions?.selectStayLength;
      stayInput.required = Boolean(type.permissions?.selectStayLength);
      if (type.defaultStayDays) stayInput.value = type.defaultStayDays;
      const showEvent = Boolean(
        type.requiresEvent ||
        type.permissions?.selectEventAtRegistration ||
        type.permissions?.tagPhotosToEvent
      );
      eventField.hidden = !showEvent;
      eventSelect.required = Boolean(type.requiresEvent);
      const placeholder = eventSelect.options[0];
      if (placeholder && placeholder.value === '') {
        placeholder.textContent = type.requiresEvent ? 'Select an event...' : 'No event (just visiting)';
      }
    }

    function renderPermissionCheckboxes(selected = {}, visitMode = 'overnight') {
      const container = document.getElementById('guestTypePermissions');
      if (!container) return;
      container.innerHTML = '';
      Object.entries(PERMISSION_LABELS).forEach(([key, label]) => {
        const wrapper = document.createElement('label');
        wrapper.className = 'admin-permission-item';
        const overnightOnly = OVERNIGHT_ONLY_PERMISSIONS.has(key);
        if (visitMode === 'day' && overnightOnly) {
          wrapper.classList.add('admin-permission-disabled');
        }
        const input = document.createElement('input');
        input.type = 'checkbox';
        input.dataset.permission = key;
        input.checked = visitMode === 'day' && overnightOnly ? false : Boolean(selected[key]);
        input.disabled = visitMode === 'day' && overnightOnly;
        wrapper.appendChild(input);
        wrapper.appendChild(document.createTextNode(' ' + label));
        container.appendChild(wrapper);
      });
    }

    function readPermissionCheckboxes() {
      const permissions = {};
      document.querySelectorAll('#guestTypePermissions input[data-permission]').forEach(input => {
        permissions[input.dataset.permission] = input.checked;
      });
      return permissions;
    }

    function resetGuestTypeForm() {
      document.getElementById('guestTypeEditId').value = '';
      document.getElementById('guestTypeFormTitle').textContent = 'Add Guest Type';
      document.getElementById('guestTypeForm').reset();
      document.getElementById('guestTypeVisitMode').value = 'overnight';
      document.getElementById('guestTypeRequiresRoom').checked = true;
      document.getElementById('guestTypeRequiresEvent').checked = false;
      document.getElementById('guestTypeEnabled').checked = true;
      document.getElementById('guestTypeOvernightFields').hidden = false;
      document.getElementById('guestTypeDayFields').hidden = true;
      renderPermissionCheckboxes({}, 'overnight');
    }

    function updateGuestTypeFormMode() {
      const visitMode = document.getElementById('guestTypeVisitMode').value;
      document.getElementById('guestTypeOvernightFields').hidden = visitMode !== 'overnight';
      document.getElementById('guestTypeDayFields').hidden = visitMode !== 'day';
      renderPermissionCheckboxes(readPermissionCheckboxes(), visitMode);
    }

    async function loadGuestTypesAdmin() {
      try {
        const res = await authFetch('/admin-api/guest-types');
        if (!res.ok) return;
        const types = await res.json();
        cachedGuestTypes = types;
        const container = document.getElementById('guestTypeList');
        container.innerHTML = '';
        if (types.length === 0) {
          container.innerHTML = '<p class="admin-muted">No guest types configured.</p>';
          return;
        }
        types.forEach((type, index) => {
          const div = document.createElement('div');
          div.className = 'admin-item';
          const status = type.enabled ? 'Enabled' : 'Disabled';
          div.innerHTML = `<strong>${escapeHtml(type.name)}</strong> <span class="admin-muted">(${escapeHtml(type.visitMode)}, ${status})</span><br><small>${escapeHtml(type.description || '')}</small>`;

          const upBtn = document.createElement('button');
          upBtn.textContent = 'Move Up';
          upBtn.className = 'btn-secondary';
          upBtn.disabled = index === 0;
          upBtn.onclick = () => reorderGuestType(index, -1);

          const downBtn = document.createElement('button');
          downBtn.textContent = 'Move Down';
          downBtn.className = 'btn-secondary';
          downBtn.disabled = index === types.length - 1;
          downBtn.onclick = () => reorderGuestType(index, 1);

          const editBtn = document.createElement('button');
          editBtn.textContent = 'Edit';
          editBtn.onclick = () => editGuestType(type);

          const disableBtn = document.createElement('button');
          disableBtn.textContent = type.enabled ? 'Disable' : 'Enable';
          disableBtn.className = 'btn-danger-inline';
          disableBtn.onclick = async () => {
            const res = await authFetch(`/admin-api/guest-types/${encodeURIComponent(type.id)}`, {
              method: 'PATCH',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ ...type, enabled: !type.enabled })
            });
            if (res.ok) loadGuestTypesAdmin();
            else alert('Failed: ' + await res.text());
          };

          div.appendChild(upBtn);
          div.appendChild(downBtn);
          div.appendChild(editBtn);
          div.appendChild(disableBtn);
          container.appendChild(div);
        });
        if (!document.getElementById('guestTypeEditId').value) {
          resetGuestTypeForm();
        }
      } catch (err) {
        console.error('Failed to load guest types:', err);
      }
    }

    async function reorderGuestType(index, direction) {
      const res = await authFetch('/admin-api/guest-types');
      if (!res.ok) return;
      const types = await res.json();
      const target = index + direction;
      if (target < 0 || target >= types.length) return;
      const order = types.map(type => type.id);
      [order[index], order[target]] = [order[target], order[index]];
      const reorderRes = await authFetch('/admin-api/guest-types/reorder', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ order })
      });
      if (reorderRes.ok) loadGuestTypesAdmin();
    }

    function editGuestType(type) {
      document.getElementById('guestTypeEditId').value = type.id;
      document.getElementById('guestTypeFormTitle').textContent = 'Edit Guest Type';
      document.getElementById('guestTypeName').value = type.name;
      document.getElementById('guestTypeDescription').value = type.description || '';
      document.getElementById('guestTypeVisitMode').value = type.visitMode;
      document.getElementById('guestTypeDefaultStayDays').value = type.defaultStayDays || 7;
      document.getElementById('guestTypeDefaultDayHours').value = type.defaultDayVisitHours || 8;
      document.getElementById('guestTypeRequiresRoom').checked = Boolean(type.requiresRoom);
      document.getElementById('guestTypeRequiresEvent').checked = Boolean(type.requiresEvent);
      document.getElementById('guestTypeEnabled').checked = Boolean(type.enabled);
      updateGuestTypeFormMode();
      renderPermissionCheckboxes(type.permissions || {}, type.visitMode);
    }

    document.getElementById('guestTypeVisitMode')?.addEventListener('change', updateGuestTypeFormMode);
    document.getElementById('guestTypeCancelBtn')?.addEventListener('click', resetGuestTypeForm);
    document.getElementById('adminGuestType')?.addEventListener('change', updateAdminRegistrationFields);

    document.getElementById('guestTypeForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const editId = document.getElementById('guestTypeEditId').value;
      const visitMode = document.getElementById('guestTypeVisitMode').value;
      const payload = {
        name: document.getElementById('guestTypeName').value.trim(),
        description: document.getElementById('guestTypeDescription').value.trim(),
        visitMode,
        requiresRoom: document.getElementById('guestTypeRequiresRoom').checked,
        requiresEvent: document.getElementById('guestTypeRequiresEvent').checked,
        enabled: document.getElementById('guestTypeEnabled').checked,
        permissions: readPermissionCheckboxes()
      };
      if (visitMode === 'overnight') {
        payload.defaultStayDays = parseInt(document.getElementById('guestTypeDefaultStayDays').value, 10) || 7;
      } else {
        payload.defaultDayVisitHours = parseInt(document.getElementById('guestTypeDefaultDayHours').value, 10) || 8;
      }

      const url = editId ? `/admin-api/guest-types/${encodeURIComponent(editId)}` : '/admin-api/guest-types';
      const method = editId ? 'PATCH' : 'POST';
      const res = await authFetch(url, {
        method,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload)
      });
      if (res.ok) {
        resetGuestTypeForm();
        loadGuestTypesAdmin();
      } else {
        alert('Failed to save guest type: ' + await res.text());
      }
    });

    async function loadRooms() {
      const res = await authFetch('/admin-api/rooms');
      const rooms = await res.json();
      const list = document.getElementById('roomList');
      list.innerHTML = '';
      const adminRoomSelect = document.getElementById('adminGuestRoom');
      if (adminRoomSelect) {
        adminRoomSelect.innerHTML = '';
        if (rooms.length === 0) {
          const option = document.createElement('option');
          option.value = '';
          option.textContent = 'Add a room first';
          adminRoomSelect.appendChild(option);
          adminRoomSelect.disabled = true;
        } else {
          adminRoomSelect.disabled = false;
          rooms.forEach(room => {
            const option = document.createElement('option');
            option.value = room.name;
            option.textContent = room.name;
            adminRoomSelect.appendChild(option);
          });
        }
      }
      cachedRooms = rooms;
      rooms.forEach(room => {
        const li = document.createElement('li');
        const strong = document.createElement('strong');
        strong.textContent = room.name;
        li.appendChild(strong);
        li.appendChild(document.createTextNode(': '));
        if (room.dashboardUrl) {
          const link = document.createElement('a');
          link.href = room.dashboardUrl;
          link.target = '_blank';
          link.rel = 'noopener noreferrer';
          link.textContent = room.dashboardUrl;
          li.appendChild(link);
          li.appendChild(document.createTextNode(' '));
        } else {
          li.appendChild(document.createTextNode('No dashboard URL '));
        }
        const editBtn = document.createElement('button');
        editBtn.type = 'button';
        editBtn.textContent = 'Edit';
        editBtn.className = 'btn-secondary';
        editBtn.onclick = () => editRoom(room);
        li.appendChild(editBtn);
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = 'Delete';
        btn.className = 'btn-danger-inline';
        btn.onclick = () => deleteRoom(room.name);
        li.appendChild(btn);
        list.appendChild(li);
      });
    }

    function resetRoomForm() {
      document.getElementById('roomForm').reset();
      document.getElementById('roomName').readOnly = false;
      document.getElementById('roomFormTitle').textContent = 'Add Room';
      document.getElementById('roomSaveBtn').textContent = 'Save Room';
      document.getElementById('roomCancelBtn').hidden = true;
    }

    function editRoom(room) {
      document.getElementById('roomName').value = room.name;
      document.getElementById('roomName').readOnly = true;
      document.getElementById('dashboardUrl').value = room.dashboardUrl || '';
      document.getElementById('roomFormTitle').textContent = 'Update dashboard URL';
      document.getElementById('roomSaveBtn').textContent = 'Update URL';
      document.getElementById('roomCancelBtn').hidden = false;
      document.getElementById('dashboardUrl').focus();
    }

    async function deleteRoom(name) {
      await authFetch('/admin-api/rooms/' + encodeURIComponent(name), { method: 'DELETE' });
      if (document.getElementById('roomName').readOnly && document.getElementById('roomName').value === name) {
        resetRoomForm();
      }
      loadRooms();
    }

    document.getElementById('roomCancelBtn').addEventListener('click', resetRoomForm);

    document.getElementById('roomForm').addEventListener('submit', async e => {
      e.preventDefault();
      const editing = document.getElementById('roomName').readOnly;
      const name = document.getElementById('roomName').value.trim();
      const dashboardUrl = document.getElementById('dashboardUrl').value.trim();
      const res = await authFetch(editing ? '/admin-api/rooms/' + encodeURIComponent(name) : '/admin-api/rooms', {
        method: editing ? 'PATCH' : 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(editing ? { dashboardUrl } : { name, dashboardUrl })
      });
      if (!res.ok) {
        alert('Failed to save room: ' + await res.text());
        return;
      }
      resetRoomForm();
      loadRooms();
    });

    function renderDeploymentStatus(data) {
      const container = document.getElementById('deploymentStatus');
      if (!data) {
        container.innerHTML = '<p class="admin-muted">Deployment status has not been loaded yet.</p>';
        return;
      }
      const storageOk = data.storage.exists && data.storage.isDirectory && data.storage.writable;
      const proxyText = data.reverseProxy.httpsDetected
        ? 'HTTPS detected'
        : (data.reverseProxy.usingForwardedHeaders ? 'Forwarded headers seen, HTTPS not detected' : 'Direct/internal request');
      let html = '';
      html += `<p><strong>App:</strong> ${statusBadge(data.app.status === 'ok', 'OK')} `;
      html += `<small>v${escapeHtml(data.app.version)} | ${escapeHtml(data.app.environment)} | uptime ${data.app.uptimeSeconds}s</small></p>`;
      html += `<p><strong>Upload storage:</strong> ${statusBadge(storageOk)} `;
      html += `<small>${escapeHtml(data.storage.path)} (exists: ${data.storage.exists ? 'yes' : 'no'}, writable: ${data.storage.writable ? 'yes' : 'no'})</small></p>`;
      if (data.storage.error) {
        html += `<p class="admin-error-text"><small>${escapeHtml(data.storage.error)}</small></p>`;
      }
      html += `<p><strong>Reverse proxy:</strong> ${escapeHtml(proxyText)} `;
      html += `<small>host: ${escapeHtml(data.reverseProxy.forwardedHost || data.reverseProxy.host || 'unknown')}, proto: ${escapeHtml(data.reverseProxy.forwardedProto || 'none')}</small></p>`;
      html += `<p><strong>Public portal URL:</strong> <code>${escapeHtml(data.portal?.publicUrl || 'Using current request host')}</code></p>`;
      html += `<p><strong>Admin login:</strong> <code>${escapeHtml(data.admin?.username || 'admin')}</code> <small>(sign-in form on this page)</small></p>`;
      html += `<p><strong>Data:</strong> ${data.data.rooms} room(s), ${data.data.registrationHistory} registration history entr${data.data.registrationHistory === 1 ? 'y' : 'ies'}, ${data.data.guestNotes ?? 0} guest note(s), ${data.data.activeGuestSessions} active guest session(s), ${data.data.expiredGuestSessions} expired session(s), ${data.data.pendingSessionCodes} pending code(s)</p>`;
      if (data.guestEntry) {
        html += '<div class="admin-card">';
        html += `<h3>Guest Entry Health</h3>`;
        html += `<p><strong>Status:</strong> ${statusBadge(data.guestEntry.ok, data.guestEntry.ok ? 'Ready' : 'Needs attention')} `;
        html += `<span>${escapeHtml(data.guestEntry.summary || '')}</span></p>`;
        html += `<p><strong>Rooms visible to guests:</strong> ${escapeHtml(String(data.guestEntry.roomCount || 0))}</p>`;
        html += '<ul class="admin-list">';
        (data.guestEntry.checks || []).forEach(check => {
          html += `<li>${statusBadge(Boolean(check.ok), check.ok ? 'OK' : 'Needs attention')} <code>${escapeHtml(check.path || '')}</code>`;
          if (check.detail) html += `<br><small>${escapeHtml(check.detail)}</small>`;
          html += '</li>';
        });
        html += '</ul>';
        html += '</div>';
      }
      if (data.dashboards.rooms.length > 0) {
        html += '<p><strong>Dashboard URLs:</strong></p><ul>';
        data.dashboards.rooms.forEach(room => {
          let result = 'not checked';
          if (room.checked) {
            if (!room.reachable) {
              const why = room.error ? `: ${room.error}` : '';
              const code = room.status ? ` (${room.status})` : '';
              result = `not reachable${why}${code}`;
            } else if (room.authRequired) {
              result = `reachable, sign-in required (${room.status})`;
            } else {
              result = `reachable (${room.status || 'no status'})`;
            }
          }
          html += `<li>${escapeHtml(room.name)} - ${escapeHtml(result)}<br><small>${dashboardAnchor(room.dashboardUrl)}</small></li>`;
        });
        html += '</ul>';
      } else {
        html += '<p><strong>Dashboard URLs:</strong> No rooms configured.</p>';
      }
      html += `<p><small>Generated ${escapeHtml(new Date(data.generatedAt).toLocaleString())}</small></p>`;
      container.innerHTML = html;
    }

    async function loadDeploymentStatus(checkUrls = false) {
      const container = document.getElementById('deploymentStatus');
      container.innerHTML = '<p class="admin-muted">Checking deployment status...</p>';
      try {
        const res = await authFetch('/admin-api/deployment-status?checkUrls=' + (checkUrls ? 'true' : 'false'));
        if (!res.ok) {
          container.innerHTML = '<p class="admin-error-text">Failed to load deployment status: ' + escapeHtml(await res.text()) + '</p>';
          return;
        }
        renderDeploymentStatus(await res.json());
      } catch (err) {
        container.innerHTML = '<p class="admin-error-text">Failed to load deployment status: ' + escapeHtml(err.message) + '</p>';
      }
    }

    document.getElementById('refreshDeploymentStatus')?.addEventListener('click', () => loadDeploymentStatus(false));
    document.getElementById('checkDashboardUrls')?.addEventListener('click', () => loadDeploymentStatus(true));

    document.getElementById('expirationForm').addEventListener('submit', async (e) => {
      e.preventDefault();
      const res = await authFetch('/admin-api/session-expiration', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ minutes: parseInt(document.getElementById('expirationMinutes').value, 10) })
      });
      if (res.ok) {
        const data = await res.json();
        document.getElementById('expirationMinutes').value = data.minutes || 10;
        alert('Device link code expiration updated.');
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    async function loadSessions() {
      const res = await authFetch('/admin-api/sessions');
      const sessions = await res.json();
      const ul = document.getElementById('sessionList');
      ul.innerHTML = '';
      sessions.forEach(sess => {
        const li = document.createElement('li');
        const guest = sess.guest && typeof sess.guest === 'object' ? sess.guest : null;
        const who = guest && guest.name
          ? `${guest.name} (${guest.room || 'no room'})`
          : 'pending device link';
        li.textContent = `${sess.code} → ${who} [${Math.ceil(sess.minutesLeft)}m]`;
        const btn = document.createElement('button');
        btn.textContent = 'Revoke';
        btn.className = 'btn-danger-inline';
        btn.onclick = async () => {
          await authFetch('/admin-api/sessions/' + sess.code, { method: 'DELETE' });
          loadSessions();
        };
        li.appendChild(btn);
        ul.appendChild(li);
      });
    }

    async function loadAdminAccountInfo() {
      const container = document.getElementById('adminAccountInfo');
      if (!container) return;
      container.innerHTML = '<p class="admin-muted">Loading account details...</p>';
      try {
        const res = await authFetch('/admin-api/deployment-status');
        if (!res.ok) {
          container.innerHTML = '<p class="admin-error-text">Failed to load admin account details.</p>';
          return;
        }
        const data = await res.json();
        const username = data.admin?.username || 'admin';
        container.innerHTML = `<p><strong>Username:</strong> <code>${escapeHtml(username)}</code></p><p class="admin-help">Sign in on this page with that username and password. Scripts may still send HTTP Basic Auth. To change the password, use updateguest on the portal host.</p>`;
      } catch (err) {
        container.innerHTML = '<p class="admin-error-text">Failed to load admin account details: ' + escapeHtml(err.message) + '</p>';
      }
    }

    async function loadUnifi() {
      try {
        const res = await authFetch('/admin-api/unifi');
        if (!res.ok) return;
        const data = await res.json();
        document.getElementById('unifiConsoleUrl').value = data.consoleUrl || '';
        document.getElementById('unifiSiteId').value = data.siteId || '';
        document.getElementById('unifiApiKey').value = '';
        document.getElementById('unifiTlsFingerprint').value = data.tlsFingerprint || '';
        document.getElementById('unifiTlsInsecure').checked = Boolean(data.tlsInsecure);
        document.getElementById('unifiKeyStatus').textContent = data.apiKeyConfigured
          ? 'An API key is saved on this server.'
          : 'No API key is saved yet.';
        const warning = document.getElementById('unifiTlsWarning');
        if (warning) warning.hidden = !data.tlsUnverifiedWarning;
      } catch {}
    }

    document.getElementById('unifiCapturePin').addEventListener('click', async () => {
      const res = await authFetch('/admin-api/unifi/capture-pin', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          consoleUrl: document.getElementById('unifiConsoleUrl').value.trim()
        })
      });
      if (res.ok) {
        await loadUnifi();
        alert('Controller fingerprint saved.');
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    document.getElementById('unifiForm').addEventListener('submit', async (e) => {
      e.preventDefault();
      const res = await authFetch('/admin-api/unifi', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          consoleUrl: document.getElementById('unifiConsoleUrl').value.trim(),
          siteId: document.getElementById('unifiSiteId').value.trim(),
          apiKey: document.getElementById('unifiApiKey').value,
          tlsFingerprint: document.getElementById('unifiTlsFingerprint').value.trim(),
          tlsInsecure: document.getElementById('unifiTlsInsecure').checked
        })
      });
      if (res.ok) {
        document.getElementById('unifiApiKey').value = '';
        await loadUnifi();
        alert('UniFi connection saved.');
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    async function loadExpiration() {
      try {
        const res = await authFetch('/admin-api/session-expiration');
        if (res.ok) {
          const data = await res.json();
          document.getElementById('expirationMinutes').value = data.minutes || 10;
        }
      } catch {}
    }

    async function loadPortalUrl() {
      try {
        const res = await authFetch('/admin-api/portal-url');
        if (res.ok) {
          const data = await res.json();
          document.getElementById('portalPublicUrl').value = data.portalPublicUrl || '';
        }
      } catch {}
    }

    document.getElementById('portalUrlForm').addEventListener('submit', async (e) => {
      e.preventDefault();
      const res = await authFetch('/admin-api/portal-url', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ portalPublicUrl: document.getElementById('portalPublicUrl').value.trim() })
      });
      if (res.ok) {
        const data = await res.json();
        document.getElementById('portalPublicUrl').value = data.portalPublicUrl || '';
        alert(data.portalPublicUrl ? 'Portal URL updated.' : 'Portal URL cleared; request host will be used.');
        if (activeTab === 'overview') loadDeploymentStatus(false);
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    async function loadGuests() {
      try {
        const res = await authFetch('/admin-api/guests');
        if (!res.ok) return;
        const guests = await res.json();
        const container = document.getElementById('guestList');
        container.innerHTML = '';
        if (!guests || guests.length === 0) {
          container.innerHTML = '<p class="admin-muted">No registration history</p>';
          return;
        }
        guests.forEach(g => {
          const div = document.createElement('div');
          div.className = 'admin-item';
          const status = g.hasActiveSession
            ? '<span class="admin-ok">Active session</span>'
            : '<span class="admin-muted">No active session</span>';
          div.innerHTML = `<strong>${escapeHtml(g.name)}</strong> - ${escapeHtml(g.guestTypeName || 'Guest')} (${escapeHtml(g.visitMode || '')}) - Room: ${escapeHtml(g.room || '—')}<br><small>Registered ${new Date(g.timestamp).toLocaleString()} | ${status}</small>`;
          const removeBtn = document.createElement('button');
          removeBtn.textContent = 'Remove';
          removeBtn.className = 'btn-danger-inline';
          removeBtn.onclick = async () => {
            const endSession = g.hasActiveSession && confirm('Also end this guest\'s active session and turn off their internet access?');
            const url = `/admin-api/guests/${encodeURIComponent(g.guestId)}?endSession=${endSession ? 'true' : 'false'}`;
            const delRes = await authFetch(url, { method: 'DELETE' });
            if (delRes.ok) {
              loadGuests();
              loadGuestSessions();
              if (activeTab === 'overview') loadDeploymentStatus(false);
            } else {
              alert('Failed to remove history entry: ' + await delRes.text());
            }
          };
          div.appendChild(removeBtn);
          container.appendChild(div);
        });
      } catch (err) {
        console.error('Failed to load registration history:', err);
      }
    }

    document.getElementById('purgeInactiveHistory')?.addEventListener('click', async () => {
      if (!confirm('Remove registration history entries that no longer have an active session?')) return;
      const res = await authFetch('/admin-api/guests/purge-history', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ inactiveOnly: true })
      });
      if (res.ok) {
        const data = await res.json();
        alert('Removed ' + data.removed + ' history entr' + (data.removed === 1 ? 'y' : 'ies') + '.');
        loadGuests();
        if (activeTab === 'overview') loadDeploymentStatus(false);
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    document.getElementById('purgeAllHistory')?.addEventListener('click', async () => {
      if (!confirm('Clear ALL registration history? Active sessions will remain until checked out.')) return;
      const res = await authFetch('/admin-api/guests/purge-history', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ inactiveOnly: false })
      });
      if (res.ok) {
        const data = await res.json();
        alert('Removed ' + data.removed + ' history entr' + (data.removed === 1 ? 'y' : 'ies') + '.');
        loadGuests();
        if (activeTab === 'overview') loadDeploymentStatus(false);
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    document.getElementById('adminRegisterForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const resultBox = document.getElementById('adminRegisterResult');
      const type = getSelectedAdminGuestType();
      if (!type) {
        resultBox.innerHTML = '<p class="admin-error-text">Select a guest type.</p>';
        return;
      }
      try {
        const payload = {
          name: document.getElementById('adminGuestName').value.trim(),
          guestTypeId: type.id
        };
        if (type.requiresRoom) {
          payload.room = document.getElementById('adminGuestRoom').value;
        } else {
          const room = document.getElementById('adminGuestRoom').value;
          if (room) payload.room = room;
        }
        if (type.permissions?.selectStayLength) {
          payload.stayDays = parseInt(document.getElementById('adminGuestStayDays').value, 10) || type.defaultStayDays || 7;
        }
        const eventName = getAdminRegistrationEventName();
        if (type.requiresEvent) {
          if (!eventName) {
            resultBox.innerHTML = '<p class="admin-error-text">Select or enter an event.</p>';
            return;
          }
          payload.eventName = eventName;
        } else if (eventName) {
          payload.eventName = eventName;
        }
        const res = await authFetch('/admin-api/guests', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload)
        });
        if (!res.ok) {
          resultBox.innerHTML = '<p class="admin-error-text">Registration failed: ' + escapeHtml(await res.text()) + '</p>';
          return;
        }
        const data = await res.json();
        resultBox.innerHTML = `
          <div class="admin-card admin-ok-block">
            <p><strong>Guest registered.</strong> ${escapeHtml(data.guest.name)} (${escapeHtml(data.guest.guestTypeName || 'Guest')}).</p>
            <p><small>Checkout: ${escapeHtml(new Date(data.guest.checkoutDate).toLocaleString())}</small></p>
            <p class="admin-mono">Token: ${escapeHtml(data.token)}</p>
          </div>`;
        document.getElementById('adminRegisterForm').reset();
        document.getElementById('adminGuestStayDays').value = '7';
        loadGuests();
        loadGuestSessions();
        if (activeTab === 'overview') loadDeploymentStatus(false);
      } catch (err) {
        resultBox.innerHTML = '<p class="admin-error-text">Registration failed: ' + escapeHtml(err.message) + '</p>';
      }
    });

    async function loadBackground() {
      try {
        const res = await authFetch('/admin-api/background');
        const data = await res.json();
        const img = document.getElementById('bgImage');
        const noText = document.getElementById('noBgText');
        if (data.backgroundImage) {
          img.src = data.backgroundImage;
          img.hidden = false;
          noText.hidden = true;
        } else {
          img.hidden = true;
          noText.hidden = false;
        }
      } catch (err) {
        console.error('Failed to load background:', err);
      }
    }

    document.getElementById('bgForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const fileInput = document.getElementById('bgFile');
      if (!fileInput.files[0]) {
        alert('Please select an image');
        return;
      }
      const formData = new FormData();
      formData.append('background', fileInput.files[0]);
      const res = await authFetch('/admin-api/background', { method: 'POST', body: formData });
      if (res.ok) {
        alert('Background image uploaded!');
        fileInput.value = '';
        loadBackground();
      } else {
        alert('Upload failed: ' + await res.text());
      }
    });

    document.getElementById('removeBg')?.addEventListener('click', async () => {
      if (!confirm('Remove the background image?')) return;
      const res = await authFetch('/admin-api/background', { method: 'DELETE' });
      if (res.ok) {
        alert('Background removed');
        loadBackground();
      }
    });

    async function loadUploadPath() {
      try {
        const res = await authFetch('/admin-api/upload-path');
        if (!res.ok) return;
        const data = await res.json();
        const status = document.getElementById('uploadPathStatus');
        const writableIcon = data.writable ? 'yes' : 'no';
        const existsIcon = data.exists ? 'yes' : 'no';
        status.innerHTML = `<strong>Current:</strong> ${escapeHtml(data.path)}<br><small>Exists: ${existsIcon} &nbsp; Writable: ${writableIcon}</small>`;
        document.getElementById('uploadPathInput').placeholder = data.path;
      } catch (err) {
        console.error('Failed to load upload path:', err);
      }
    }

    document.getElementById('uploadPathForm')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const newPath = document.getElementById('uploadPathInput').value.trim();
      if (!newPath) return;
      const res = await authFetch('/admin-api/upload-path', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ path: newPath })
      });
      if (res.ok) {
        alert('Upload path updated!');
        document.getElementById('uploadPathInput').value = '';
        loadUploadPath();
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    document.getElementById('resetUploadPath')?.addEventListener('click', async () => {
      if (!confirm('Reset upload path to the default (./uploads)?')) return;
      const res = await authFetch('/admin-api/upload-path', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ path: '' })
      });
      if (res.ok) {
        alert('Upload path reset to default.');
        loadUploadPath();
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    function formatBytes(bytes) {
      if (bytes === 0) return '0 B';
      const units = ['B', 'KB', 'MB', 'GB'];
      const i = Math.floor(Math.log(bytes) / Math.log(1024));
      return (bytes / Math.pow(1024, i)).toFixed(i > 0 ? 1 : 0) + ' ' + units[i];
    }

    function fileExtension(name) {
      const index = name.lastIndexOf('.');
      return index >= 0 ? name.substring(index).toLowerCase() : '';
    }

    function isPreviewableImage(name) {
      return ['.jpg', '.jpeg', '.png', '.gif', '.webp'].includes(fileExtension(name));
    }

    function formatEventLabel(name) {
      return name === 'General' ? 'No event' : name;
    }

    async function loadPhotos() {
      try {
        const res = await authFetch('/admin-api/uploads');
        if (!res.ok) return;
        const data = await res.json();
        const container = document.getElementById('photoFolderList');
        container.innerHTML = '';
        if (!data.folders || data.folders.length === 0) {
          container.innerHTML = '<p class="admin-muted">No guest photos uploaded yet</p>';
          return;
        }
        data.folders.forEach(folder => {
          const div = document.createElement('div');
          div.className = 'admin-item';
          div.innerHTML = `<strong>${escapeHtml(folder.name)}</strong><span class="admin-item-meta">${folder.fileCount} file${folder.fileCount !== 1 ? 's' : ''} &bull; ${formatBytes(folder.totalSize)}</span>`;

          const filesByEvent = new Map();
          (folder.files || []).forEach(file => {
            const eventName = file.event || 'General';
            if (!filesByEvent.has(eventName)) {
              filesByEvent.set(eventName, []);
            }
            filesByEvent.get(eventName).push(file);
          });

          [...filesByEvent.entries()]
            .sort((a, b) => a[0].localeCompare(b[0]))
            .forEach(([eventName, eventFiles]) => {
              if (filesByEvent.size > 1) {
                const eventHeading = document.createElement('h4');
                eventHeading.className = 'admin-photo-event-heading';
                eventHeading.textContent = `Event: ${formatEventLabel(eventName)} (${eventFiles.length})`;
                div.appendChild(eventHeading);
              }

              const fileGrid = document.createElement('div');
              fileGrid.className = 'admin-photo-grid';
              eventFiles.forEach(file => {
                const fileCard = document.createElement('div');
                fileCard.className = 'admin-photo-card';

                const preview = document.createElement('a');
                preview.className = 'admin-photo-preview';
                preview.href = file.url;
                preview.target = '_blank';
                preview.rel = 'noopener';
                if (isPreviewableImage(file.name)) {
                  const img = document.createElement('img');
                  img.src = file.url;
                  img.alt = file.name;
                  preview.appendChild(img);
                } else {
                  preview.textContent = fileExtension(file.name).toUpperCase().replace('.', '') || 'FILE';
                }

                const meta = document.createElement('div');
                meta.className = 'admin-photo-meta';
                const eventLine = filesByEvent.size > 1
                  ? ''
                  : `<span class="admin-photo-event-label">Event: ${escapeHtml(formatEventLabel(eventName))}</span><br>`;
                meta.innerHTML = `${eventLine}<strong>${escapeHtml(file.name)}</strong><br><span>${formatBytes(file.size)}</span><br><small>${escapeHtml(file.uploadedAt ? new Date(file.uploadedAt).toLocaleString() : 'Upload time unavailable')}</small>`;

                const fileDownloadBtn = document.createElement('button');
                fileDownloadBtn.type = 'button';
                fileDownloadBtn.textContent = 'Download file';
                fileDownloadBtn.addEventListener('click', () => {
                  const path = file.url.startsWith('/') ? file.url : new URL(file.url, window.location.origin).pathname;
                  const sep = path.includes('?') ? '&' : '?';
                  downloadFile(`${path}${sep}download=1`, file.name);
                });

                fileCard.appendChild(preview);
                fileCard.appendChild(meta);
                fileCard.appendChild(fileDownloadBtn);
                fileGrid.appendChild(fileCard);
              });
              div.appendChild(fileGrid);
            });
          const downloadBtn = document.createElement('button');
          downloadBtn.textContent = 'Download';
          downloadBtn.onclick = () => downloadFile('/admin-api/uploads/download/' + encodeURIComponent(folder.name), folder.name + '.zip');
          div.appendChild(downloadBtn);
          const deleteBtn = document.createElement('button');
          deleteBtn.textContent = 'Delete';
          deleteBtn.className = 'btn-danger-inline';
          deleteBtn.onclick = async () => {
            if (!confirm('Delete "' + folder.name + '" and all its photos?')) return;
            const delRes = await authFetch('/admin-api/uploads/' + encodeURIComponent(folder.name), { method: 'DELETE' });
            if (delRes.ok) loadPhotos();
            else alert('Delete failed: ' + await delRes.text());
          };
          div.appendChild(deleteBtn);
          container.appendChild(div);
        });
      } catch (err) {
        console.error('Failed to load photos:', err);
      }
    }

    function sameOriginPath(url) {
      if (!url || url.startsWith('/')) return url;
      try {
        const parsed = new URL(url, window.location.origin);
        if (parsed.origin !== window.location.origin) {
          throw new Error('refusing cross-origin download');
        }
        return `${parsed.pathname}${parsed.search}`;
      } catch (err) {
        throw new Error('Invalid download URL');
      }
    }

    async function downloadFile(url, filename) {
      const path = sameOriginPath(url);
      const res = await authFetch(path);
      if (!res.ok) {
        alert('Download failed: ' + await res.text());
        return;
      }
      const blob = await res.blob();
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = filename;
      a.click();
      URL.revokeObjectURL(a.href);
    }

    document.getElementById('downloadAllPhotos')?.addEventListener('click', () => {
      downloadFile('/admin-api/uploads/download-all', 'guest-photos-' + new Date().toISOString().split('T')[0] + '.zip');
    });

    document.getElementById('exportGuestSessions')?.addEventListener('click', () => {
      downloadFile('/admin-api/guest-sessions.csv', 'active-guest-sessions.csv');
    });

    document.getElementById('exportGuestHistory')?.addEventListener('click', () => {
      downloadFile('/admin-api/guests.csv', 'registration-history.csv');
    });

    document.getElementById('deleteAllPhotos')?.addEventListener('click', async () => {
      if (!confirm('Delete ALL guest photo folders?')) return;
      const res = await authFetch('/admin-api/uploads', { method: 'DELETE' });
      if (res.ok) {
        alert('Deleted ' + (await res.json()).deleted + ' folder(s).');
        loadPhotos();
      } else {
        alert('Delete failed: ' + await res.text());
      }
    });

    document.getElementById('refreshPhotos')?.addEventListener('click', loadPhotos);

    async function loadGuestSessions() {
      try {
        if (cachedRooms.length === 0) {
          const roomsRes = await authFetch('/admin-api/rooms');
          cachedRooms = roomsRes.ok ? await roomsRes.json() : [];
        }
        if (cachedGuestTypes.length === 0) {
          const typesRes = await authFetch('/admin-api/guest-types');
          cachedGuestTypes = typesRes.ok ? await typesRes.json() : [];
        }
        const res = await authFetch('/admin-api/guest-sessions');
        if (!res.ok) return;
        const sessions = await res.json();
        const container = document.getElementById('guestSessionList');
        container.innerHTML = '';
        if (sessions.length === 0) {
          container.innerHTML = '<p class="admin-muted">No guest sessions</p>';
          return;
        }
        sessions.forEach(guest => {
          const div = document.createElement('div');
          div.className = 'admin-item';
          const daysLeft = Math.ceil((new Date(guest.checkoutDate) - new Date()) / (1000 * 60 * 60 * 24));
          const expiredLabel = guest.isExpired ? ' <span class="admin-error-text">(expired)</span>' : '';
          let html = `<strong>${escapeHtml(guest.name)}</strong> - ${escapeHtml(guest.guestTypeName || 'Guest')} (${escapeHtml(guest.visitMode || 'overnight')})${guest.room ? ' - Room: ' + escapeHtml(guest.room) : ''}${expiredLabel}<br>`;
          if (guest.eventName) {
            html += `<small>Event: <strong>${escapeHtml(guest.eventName)}</strong></small><br>`;
          }
          html += `<small>Checkout: ${new Date(guest.checkoutDate).toLocaleString()} (${daysLeft} days remaining)</small><br>`;
          html += `<small>${escapeHtml(internetLabel(guest.internet))}</small><br>`;
          html += `<small>Devices (${guest.devices.length}):</small><ul class="admin-device-list">`;
          guest.devices.forEach(device => {
            const ua = device.userAgent || 'Unknown device';
            html += `<li>${escapeHtml(ua.length > 50 ? ua.substring(0, 50) + '...' : ua)} <small>(${new Date(device.addedAt).toLocaleString()})</small></li>`;
          });
          html += '</ul>';
          div.innerHTML = html;

          const roomSelect = document.createElement('select');
          cachedRooms.forEach(room => {
            const option = document.createElement('option');
            option.value = room.name;
            option.textContent = room.name;
            if (room.name === guest.room) option.selected = true;
            roomSelect.appendChild(option);
          });
          const changeRoomBtn = document.createElement('button');
          changeRoomBtn.textContent = 'Change Room';
          changeRoomBtn.onclick = async () => {
            const room = roomSelect.value;
            if (!room || room === guest.room) return;
            const patchRes = await authFetch(`/admin-api/guest-sessions/${guest.id}`, {
              method: 'PATCH',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ room })
            });
            if (patchRes.ok) { loadGuestSessions(); loadGuests(); }
            else alert('Failed to change room: ' + await patchRes.text());
          };
          div.appendChild(roomSelect);
          div.appendChild(changeRoomBtn);

          const typeSelect = document.createElement('select');
          cachedGuestTypes.filter(type => type.enabled || type.id === guest.guestTypeId).forEach(type => {
            const option = document.createElement('option');
            option.value = type.id;
            option.textContent = type.name;
            if (type.id === guest.guestTypeId) option.selected = true;
            typeSelect.appendChild(option);
          });
          const changeTypeBtn = document.createElement('button');
          changeTypeBtn.textContent = 'Change Type';
          changeTypeBtn.onclick = async () => {
            const guestTypeId = typeSelect.value;
            if (!guestTypeId || guestTypeId === guest.guestTypeId) return;
            const patchRes = await authFetch(`/admin-api/guest-sessions/${guest.id}`, {
              method: 'PATCH',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ guestTypeId })
            });
            if (patchRes.ok) { loadGuestSessions(); loadGuests(); }
            else alert('Failed to change guest type: ' + await patchRes.text());
          };
          div.appendChild(typeSelect);
          div.appendChild(changeTypeBtn);

          const linkCodeBox = document.createElement('div');
          linkCodeBox.className = 'admin-link-code-box';
          linkCodeBox.hidden = true;

          const linkCodeBtn = document.createElement('button');
          linkCodeBtn.textContent = 'Generate Link Code';
          linkCodeBtn.className = 'btn-success';
          linkCodeBtn.onclick = async () => {
            linkCodeBtn.disabled = true;
            try {
              const linkRes = await authFetch(`/admin-api/guest-sessions/${guest.id}/link-code`, { method: 'POST' });
              if (!linkRes.ok) {
                alert('Failed to generate link code: ' + await linkRes.text());
                return;
              }
              const link = await linkRes.json();
              linkCodeBox.innerHTML = `
                <p><strong>Device link code:</strong> <span class="guest-code">${escapeHtml(link.code)}</span></p>
                <div class="guest-link-qr">${link.qrSvg || ''}</div>
                <p class="admin-muted">Give this code or QR to the guest. It expires in ${escapeHtml(link.expiresIn || '10 minutes')}.</p>
                <p class="admin-mono">${escapeHtml(link.linkUrl || '')}</p>
              `;
              linkCodeBox.hidden = false;
            } finally {
              linkCodeBtn.disabled = false;
            }
          };
          div.appendChild(linkCodeBtn);
          div.appendChild(linkCodeBox);

          const clearDevicesBtn = document.createElement('button');
          clearDevicesBtn.textContent = 'Clear Devices';
          clearDevicesBtn.onclick = async () => {
            if (!confirm(`Clear all linked devices for ${guest.name}?`)) return;
            const delRes = await authFetch(`/admin-api/guest-sessions/${guest.id}/devices`, { method: 'DELETE' });
            if (delRes.ok) loadGuestSessions();
            else alert('Failed to clear devices: ' + await delRes.text());
          };
          div.appendChild(clearDevicesBtn);

          const extendBtn = document.createElement('button');
          extendBtn.textContent = 'Extend Stay';
          extendBtn.onclick = async () => {
            const days = prompt('Extend stay by how many days?', '7');
            if (!days) return;
            const extRes = await authFetch(`/admin-api/guest-sessions/${guest.id}/extend`, {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ days: parseInt(days, 10) })
            });
            if (extRes.ok) {
              const body = await extRes.json();
              if (body.internet && body.internet.ok === false) {
                alert(body.internet.error);
              }
              loadGuestSessions();
              if (activeTab === 'overview') loadDeploymentStatus(false);
            } else {
              alert('Failed to extend stay');
            }
          };
          div.appendChild(extendBtn);

          if (guest.internet && guest.internet.linked && (guest.internet.state === 'authorized' || guest.internet.state === 'unknown')) {
            const revokeBtn = document.createElement('button');
            revokeBtn.textContent = 'Turn Off Internet';
            revokeBtn.className = 'btn-danger-inline';
            revokeBtn.onclick = async () => {
              if (!confirm(`Turn off internet for ${guest.name}? Their portal visit stays active.`)) return;
              const revokeRes = await authFetch(`/admin-api/guest-sessions/${guest.id}/internet/revoke`, { method: 'POST' });
              if (revokeRes.ok) loadGuestSessions();
              else alert('Failed to turn off internet: ' + await revokeRes.text());
            };
            div.appendChild(revokeBtn);
          }

          const checkoutBtn = document.createElement('button');
          checkoutBtn.textContent = 'Check Out';
          checkoutBtn.className = 'btn-danger-inline';
          checkoutBtn.onclick = async () => {
            if (!confirm(`Check out ${guest.name}? This also turns off their internet access.`)) return;
            const delRes = await authFetch(`/admin-api/guest-sessions/${guest.id}`, { method: 'DELETE' });
            if (delRes.ok) {
              const body = await delRes.json();
              if (body.internet && body.internet.ok === false) {
                alert(body.internet.error);
              } else if (body.internet && body.internet.skipped && body.internet.reason === 'not-configured') {
                alert('The visit was checked out. UniFi is not saved in Settings, so internet access was not changed.');
              } else if (body.internet && body.internet.skipped && body.internet.reason === 'not-linked') {
                alert('The visit was checked out. This stay has no phone linked from the hotspot, so internet access was not changed.');
              }
              loadGuestSessions();
              loadGuests();
              if (activeTab === 'overview') loadDeploymentStatus(false);
            } else {
              alert('Failed to check out guest: ' + await delRes.text());
            }
          };
          div.appendChild(checkoutBtn);
          container.appendChild(div);
        });
      } catch (err) {
        console.error('Failed to load guest sessions:', err);
      }
    }

    document.getElementById('purgeExpiredSessions')?.addEventListener('click', async () => {
      if (!confirm('Remove all expired guest sessions from storage?')) return;
      const res = await authFetch('/admin-api/guest-sessions/purge-expired', { method: 'POST' });
      if (res.ok) {
        alert('Removed ' + (await res.json()).removed + ' expired session(s).');
        loadGuestSessions();
        if (activeTab === 'overview') loadDeploymentStatus(false);
      } else {
        alert('Failed: ' + await res.text());
      }
    });

    document.getElementById('refreshGuestSessions')?.addEventListener('click', loadGuestSessions);

    async function loadGuestNotes() {
      const container = document.getElementById('guestNoteList');
      if (!container) return;
      try {
        const res = await authFetch('/admin-api/guest-notes');
        if (!res.ok) {
          container.innerHTML = '<p class="admin-error-text">Failed to load guest notes.</p>';
          return;
        }
        const data = await res.json();
        const notes = data.notes || [];
        container.innerHTML = '';
        if (notes.length === 0) {
          container.innerHTML = '<p class="admin-muted">No guest notes yet</p>';
          return;
        }
        notes.forEach(note => {
          const div = document.createElement('div');
          div.className = 'admin-item admin-guest-note';
          const updated = note.updatedAt || note.createdAt;
          let html = `<strong>${escapeHtml(note.guestName || 'Guest')}</strong>`;
          if (note.room) html += ` — Room: ${escapeHtml(note.room)}`;
          html += '<br>';
          if (note.eventName) {
            html += `<small>Event: <strong>${escapeHtml(note.eventName)}</strong></small><br>`;
          }
          html += `<small>Saved: ${new Date(updated).toLocaleString()}</small>`;
          if (note.createdAt && note.updatedAt && note.updatedAt !== note.createdAt) {
            html += `<small> · Updated: ${new Date(note.updatedAt).toLocaleString()}</small>`;
          }
          html += `<div class="admin-guest-note-body">${escapeHtml(note.text)}</div>`;
          div.innerHTML = html;

          const deleteBtn = document.createElement('button');
          deleteBtn.textContent = 'Delete';
          deleteBtn.className = 'btn-danger';
          deleteBtn.onclick = async () => {
            if (!confirm('Delete this guest note?')) return;
            const delRes = await authFetch(`/admin-api/guest-notes/${encodeURIComponent(note.id)}`, {
              method: 'DELETE'
            });
            if (delRes.ok) {
              loadGuestNotes();
              if (activeTab === 'overview') loadDeploymentStatus(false);
            } else {
              alert('Delete failed: ' + await delRes.text());
            }
          };
          div.appendChild(deleteBtn);
          container.appendChild(div);
        });
      } catch (err) {
        container.innerHTML = '<p class="admin-error-text">Failed to load guest notes.</p>';
        console.error('Failed to load guest notes:', err);
      }
    }

    document.getElementById('refreshGuestNotes')?.addEventListener('click', loadGuestNotes);

    initAdmin();
  