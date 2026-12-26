    (function rememberUnifiGuest() {
      const params = new URLSearchParams(window.location.search);
      const mac = /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/i;
      const id = params.get('id') || '';
      if (!mac.test(id)) return;
      const ap = params.get('ap') || '';
      const t = params.get('t') || '';
      const ssid = params.get('ssid') || '';
      if (ap && !mac.test(ap)) return;
      if (t && !/^[0-9]{1,16}$/.test(t)) return;
      if (ssid.length > 64) return;
      try {
        sessionStorage.setItem('unifiGuest', JSON.stringify({ id: id.toLowerCase(), ap: ap.toLowerCase(), t, ssid }));
      } catch (err) {
        return;
      }
      params.delete('ap');
      params.delete('id');
      params.delete('t');
      params.delete('ssid');
      params.delete('url');
      const remaining = params.toString();
      const next = window.location.pathname + (remaining ? `?${remaining}` : '') + window.location.hash;
      window.history.replaceState(null, '', next);
    })();

    (function showUnifiLandingError() {
      const params = new URLSearchParams(window.location.search);
      const reason = params.get('unifiError');
      if (!reason) return;
      const message = reason === 'controller'
        ? 'Guest Wi-Fi verification is unavailable. Ask your host to check the UniFi connection.'
        : 'This phone is not on the guest network right now. Reconnect to guest Wi-Fi and try again.';
      window.addEventListener('DOMContentLoaded', () => {
        alert(message);
      });
      params.delete('unifiError');
      const remaining = params.toString();
      const next = window.location.pathname + (remaining ? `?${remaining}` : '') + window.location.hash;
      window.history.replaceState(null, '', next);
    })();

    function continueCodeFromPage() {
      const params = new URLSearchParams(window.location.search);
      const fromQuery = params.get('c') || params.get('linkCode') || '';
      return fromQuery.trim().toUpperCase();
    }

    const pendingContinueCode = continueCodeFromPage();
    if (pendingContinueCode) {
      document.getElementById('mainContainer').hidden = true;
      document.getElementById('heroView').hidden = true;
    }

    let guestTypes = [];
    let events = [];
    let hasBackground = false;
    let registrationHost = document.getElementById('inlineRegistrationHost');

    function escapeHtml(text) {
      const div = document.createElement('div');
      div.textContent = text;
      return div.innerHTML;
    }

    function mountRegistrationForm(useModal) {
      const form = document.getElementById('registrationForm');
      const target = useModal
        ? document.getElementById('registrationModalBody')
        : document.getElementById('inlineRegistrationHost');
      if (form.parentElement !== target) {
        target.appendChild(form);
      }
      document.getElementById('backToHeroBtn').hidden = !useModal;
    }

    function applyBackground(data) {
      if (data.backgroundImage) {
        hasBackground = true;
        document.body.classList.add('has-hero-background');
        document.body.style.backgroundImage = `url('${data.backgroundImage}')`;
        document.body.style.backgroundSize = 'cover';
        document.body.style.backgroundPosition = 'center';
        document.body.style.backgroundRepeat = 'no-repeat';
        document.body.style.backgroundAttachment = 'fixed';
        document.getElementById('heroView').hidden = false;
        document.getElementById('mainContainer').classList.add('registration-hidden');
        mountRegistrationForm(true);
      }
    }

    fetch('/guest/background').then(res => res.json()).then(data => {
      applyBackground(data);
    }).catch(() => {});

    function openRegistrationModal(options = {}) {
      const modal = document.getElementById('registrationModal');
      modal.hidden = false;
      modal.setAttribute('aria-hidden', 'false');
      document.body.classList.add('registration-modal-open');
      if (options.focus !== false) {
        requestAnimationFrame(() => {
          const guestType = document.getElementById('guestType');
          const focusTarget = guestType && !guestType.disabled ? guestType : document.getElementById('name');
          focusTarget?.focus({ preventScroll: true });
        });
      }
    }

    function closeRegistrationModal() {
      const modal = document.getElementById('registrationModal');
      modal.hidden = true;
      modal.setAttribute('aria-hidden', 'true');
      document.body.classList.remove('registration-modal-open');
      if (hasBackground) {
        document.getElementById('heroView').hidden = false;
      }
    }

    function showRegistrationForm(options = {}) {
      if (hasBackground) {
        openRegistrationModal(options);
        return;
      }
      document.getElementById('mainContainer').classList.remove('registration-hidden');
      requestAnimationFrame(() => {
        document.getElementById('registrationForm').scrollIntoView({ behavior: 'smooth', block: 'start' });
        if (options.focus !== false) {
          const guestType = document.getElementById('guestType');
          const focusTarget = guestType && !guestType.disabled ? guestType : document.getElementById('name');
          focusTarget?.focus({ preventScroll: true });
        }
      });
    }

    function showHeroView() {
      if (!hasBackground) return;
      closeRegistrationModal();
    }

    document.getElementById('heroRegisterBtn')?.addEventListener('click', () => showRegistrationForm());
    document.getElementById('backToHeroBtn')?.addEventListener('click', showHeroView);
    document.getElementById('closeRegistrationModal')?.addEventListener('click', showHeroView);
    document.getElementById('registrationModalBackdrop')?.addEventListener('click', showHeroView);

    function getSelectedGuestType() {
      const id = document.getElementById('guestType').value;
      return guestTypes.find(type => type.id === id) || null;
    }

    function populateEventSelect(type) {
      const eventSelect = document.getElementById('eventSelect');
      const eventNewField = document.getElementById('eventNewField');
      const eventHelp = document.getElementById('eventHelp');
      const previous = eventSelect.value;

      const requireEvent = Boolean(type?.requiresEvent);
      eventSelect.innerHTML = requireEvent
        ? '<option value="">Select an event...</option>'
        : '<option value="">No event (just visiting)</option>';
      events.forEach(event => {
        const opt = document.createElement('option');
        opt.value = event.id;
        opt.textContent = event.name;
        eventSelect.appendChild(opt);
      });

      if (type?.permissions?.createEventNames) {
        const opt = document.createElement('option');
        opt.value = '__new__';
        opt.textContent = '+ Add new event...';
        eventSelect.appendChild(opt);
      }

      if (previous && [...eventSelect.options].some(option => option.value === previous)) {
        eventSelect.value = previous;
      }

      const showNew = eventSelect.value === '__new__';
      eventNewField.hidden = !showNew;
      document.getElementById('eventName').required = showNew;

      if (events.length === 0 && !type?.permissions?.createEventNames) {
        eventHelp.textContent = 'No events are available yet. Ask your host to add events in the admin Events tab.';
      } else if (requireEvent) {
        eventHelp.textContent = 'Select the event you are visiting for.';
      } else {
        eventHelp.textContent = 'Optional: tag your stay to an event, or leave as just visiting.';
      }
    }

    function updateRegistrationFields() {
      const type = getSelectedGuestType();
      const roomField = document.getElementById('roomField');
      const stayDaysField = document.getElementById('stayDaysField');
      const eventField = document.getElementById('eventField');
      const roomSelect = document.getElementById('room');
      const stayDaysInput = document.getElementById('stayDays');
      const eventSelect = document.getElementById('eventSelect');
      const description = document.getElementById('guestTypeDescription');

      if (!type) {
        description.textContent = '';
        return;
      }

      description.textContent = type.description || '';

      roomField.hidden = !type.requiresRoom;
      roomSelect.required = Boolean(type.requiresRoom);

      stayDaysField.hidden = !type.permissions.selectStayLength;
      stayDaysInput.required = Boolean(type.permissions.selectStayLength);
      if (type.defaultStayDays) {
        stayDaysInput.value = type.defaultStayDays;
      }

      const showEvent = Boolean(
        type.requiresEvent ||
        type.permissions.selectEventAtRegistration ||
        type.permissions.tagPhotosToEvent
      );
      eventField.hidden = !showEvent;
      eventSelect.required = Boolean(type.requiresEvent);
      populateEventSelect(type);
    }

    function getRegistrationEventName(type) {
      if (!type.requiresEvent && !type.permissions.selectEventAtRegistration && !type.permissions.tagPhotosToEvent) {
        return null;
      }

      const eventSelect = document.getElementById('eventSelect');
      if (eventSelect.value === '__new__') {
        return document.getElementById('eventName').value.trim();
      }
      if (eventSelect.value) {
        return eventSelect.options[eventSelect.selectedIndex].textContent.trim();
      }
      return '';
    }

    async function loadGuestTypes() {
      const select = document.getElementById('guestType');
      try {
        const res = await fetch('/guest/guest-types');
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        guestTypes = await res.json();
        select.innerHTML = '';
        if (guestTypes.length === 0) {
          select.innerHTML = '<option value="" disabled selected>No guest types available</option>';
          select.disabled = true;
          return;
        }
        guestTypes.forEach(type => {
          const opt = document.createElement('option');
          opt.value = type.id;
          opt.textContent = type.name;
          select.appendChild(opt);
        });
        updateRegistrationFields();
      } catch (err) {
        console.error('Failed to load guest types:', err);
        select.innerHTML = '<option value="" disabled selected>Unable to load guest types</option>';
        select.disabled = true;
      }
    }

    async function loadEvents() {
      try {
        const res = await fetch('/guest/events');
        if (!res.ok) return;
        events = await res.json();
        updateRegistrationFields();
      } catch (err) {
        console.error('Failed to load events:', err);
      }
    }

    async function loadRooms() {
      const roomSelect = document.getElementById('room');
      const roomLoadError = document.getElementById('roomLoadError');

      try {
        const res = await fetch('/guest/rooms');
        if (!res.ok) throw new Error(`HTTP ${res.status}`);

        const rooms = await res.json();
        roomSelect.querySelectorAll('option:not([value=""])').forEach(opt => opt.remove());

        rooms.forEach(r => {
          const opt = document.createElement('option');
          opt.value = r.name;
          opt.textContent = r.name;
          roomSelect.appendChild(opt);
        });

        if (rooms.length === 0) {
          roomLoadError.hidden = false;
          roomLoadError.textContent = 'No rooms are configured yet. Please ask your host to add rooms in the admin panel.';
          roomSelect.disabled = true;
        } else {
          roomLoadError.hidden = true;
          roomSelect.disabled = false;
        }
      } catch (err) {
        console.error('Failed to load rooms:', err);
        roomLoadError.hidden = false;
        roomSelect.disabled = true;
      }
    }

    document.getElementById('guestType').addEventListener('change', updateRegistrationFields);
    document.getElementById('eventSelect').addEventListener('change', () => {
      const type = getSelectedGuestType();
      if (type) populateEventSelect(type);
    });
    loadGuestTypes();
    loadEvents();
    loadRooms();

    async function checkExistingSession() {
      try {
        const res = await fetch('/guest/validate', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({})
        });
        if (res.ok) {
          const data = await res.json();
          if (data.valid) {
            localStorage.setItem('guestData', JSON.stringify(data.guest));
            window.location.href = 'welcome.html';
            return true;
          }
        }
        localStorage.removeItem('guestData');
      } catch (e) {
        console.error('Token validation failed:', e);
      }
      return false;
    }
    if (!pendingContinueCode) {
      checkExistingSession().then(opened => {
        if (!opened && storedUnifiMac()) {
          const storedName = (() => {
            try {
              return JSON.parse(localStorage.getItem('guestData') || '{}').name || '';
            } catch (e) {
              return '';
            }
          })();
          if (storedName) {
            resumeVisitOnThisPhone(storedName);
          } else {
            showRecoverView();
          }
        }
      });
    }

    function applyLinkedVisit(data, arrival) {
            localStorage.setItem('guestData', JSON.stringify(data.guest));
      sessionStorage.setItem('guestArrival', arrival);
      rememberInternetResult(data.internet);
      window.location.href = 'welcome.html';
    }

    async function resumeVisitOnThisPhone(explicitName) {
      const clientMac = storedUnifiMac();
      const name = String(explicitName || document.getElementById('recoverGuestName')?.value || '').trim();
      if (!clientMac || !name) return false;
      try {
        const res = await fetch('/guest/resume', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ clientMac, name })
        });
        if (!res.ok) {
          if (res.status === 503) {
            alert(await res.text() || 'Guest Wi-Fi verification is unavailable. Ask your host to check the UniFi connection.');
          }
          return false;
        }
        applyLinkedVisit(await res.json(), 'linked');
        return true;
      } catch (err) {
        return false;
      }
    }

    async function linkDeviceWithCode(code) {
      try {
        const res = await fetch('/guest/link-device', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ code })
        });

        if (res.ok) {
          applyLinkedVisit(await res.json(), 'linked');
          return true;
        }

        // Only fall back to legacy /session/:code on 404. Other failures
        // (429/500/410) must not hit that route — it used to consume
        // device-link codes and return an empty 200.
        if (res.status !== 404) {
          alert(res.status === 410
            ? 'This guest session has expired.'
            : 'Unable to link device. Please try again in a moment.');
          return false;
        }
      } catch (e) {}

      try {
        const res = await fetch(`/session/${code}`);
        if (res.ok) {
          const guest = await res.json();
          if (!guest || !guest.name) {
            alert('Invalid or expired code.');
            return false;
          }
          localStorage.setItem('guestData', JSON.stringify(guest));
          window.location.href = 'welcome.html';
          return true;
        }
      } catch (e) {}

      alert('Invalid or expired code.');
      return false;
    }

    document.getElementById('registrationForm').addEventListener('submit', async function (e) {
      e.preventDefault();
      const type = getSelectedGuestType();
      if (!type) {
        alert('Please select a guest type.');
        return;
      }

      const payload = {
        name: document.getElementById('name').value.trim(),
        guestTypeId: type.id
      };

      if (type.requiresRoom) {
        payload.room = document.getElementById('room').value;
      } else {
        const room = document.getElementById('room').value;
        if (room) payload.room = room;
      }

      if (type.permissions.selectStayLength) {
        payload.stayDays = parseInt(document.getElementById('stayDays').value, 10) || type.defaultStayDays || 7;
      }

      const eventName = getRegistrationEventName(type);
      if (type.requiresEvent) {
        if (!eventName) {
          alert('Please select or enter an event.');
          return;
        }
        payload.eventName = eventName;
      } else if (eventName) {
        payload.eventName = eventName;
      }

      const clientMac = storedUnifiMac();
      if (clientMac) payload.clientMac = clientMac;

      try {
        const res = await fetch('/register', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload)
        });

        if (res.ok) {
          const data = await res.json();
                    localStorage.setItem('guestData', JSON.stringify(data.guest));
          sessionStorage.setItem('guestArrival', 'new');
          sessionStorage.setItem('showTutorial', '1');
          if (data.browserUrl && isCaptiveBrowser()) {
            showBrowserHandoff(handoffOpenUrl(data));
          } else if (data.browserUrl) {
            await stayForInternet();
          } else {
            window.location.href = 'welcome.html';
          }
        } else {
          alert('Registration failed: ' + (await res.text()));
        }
      } catch (err) {
        alert('Error: ' + err.message);
      }
    });

    document.getElementById('codeForm').addEventListener('submit', async function (e) {
      e.preventDefault();
      await linkDeviceWithCode(document.getElementById('sessionCode').value.trim().toUpperCase());
    });

    document.getElementById('heroCodeForm')?.addEventListener('submit', async function (e) {
      e.preventDefault();
      await linkDeviceWithCode(document.getElementById('heroSessionCode').value.trim().toUpperCase());
    });

    function storedUnifiMac() {
      try {
        const saved = JSON.parse(sessionStorage.getItem('unifiGuest') || 'null');
        return saved && typeof saved.id === 'string' ? saved.id : '';
      } catch (err) {
        return '';
      }
    }

    function showRecoverView() {
      document.getElementById('heroView').hidden = true;
      document.getElementById('mainContainer').hidden = true;
      document.getElementById('browserHandoff').hidden = true;
      const modal = document.getElementById('registrationModal');
      modal.hidden = true;
      modal.setAttribute('aria-hidden', 'true');
      document.body.classList.remove('registration-modal-open');
      document.getElementById('recoverView').hidden = false;
      document.getElementById('recoverError').hidden = true;
      const hasMac = Boolean(storedUnifiMac());
      document.getElementById('recoverPhoneForm').hidden = !hasMac;
      document.getElementById('recoverUsePhoneBtn').hidden = !hasMac;
      document.getElementById('recoverStatus').textContent = hasMac
        ? 'This phone joined guest Wi-Fi. Enter the name used at registration, or enter a device link code.'
        : 'Enter the device link code from the phone you registered with.';
    }

    document.getElementById('alreadyRegisteredLink')?.addEventListener('click', event => {
      event.preventDefault();
      showRecoverView();
    });
    document.getElementById('heroAlreadyRegistered')?.addEventListener('click', event => {
      event.preventDefault();
      showRecoverView();
    });
    document.getElementById('recoverBackBtn')?.addEventListener('click', () => {
      document.getElementById('recoverView').hidden = true;
      document.getElementById('mainContainer').hidden = false;
    });
    document.getElementById('recoverPhoneForm')?.addEventListener('submit', async event => {
      event.preventDefault();
      const error = document.getElementById('recoverError');
      error.hidden = true;
      const opened = await resumeVisitOnThisPhone();
      if (!opened) {
        error.textContent = 'Enter the name used at registration. If this phone has no visit, use a device link code or register.';
        error.hidden = false;
      }
    });
    document.getElementById('recoverCodeForm')?.addEventListener('submit', async event => {
      event.preventDefault();
      const error = document.getElementById('recoverError');
      error.hidden = true;
      const opened = await linkDeviceWithCode(document.getElementById('recoverSessionCode').value.trim().toUpperCase());
      if (!opened) {
        error.textContent = 'That code did not open a visit.';
        error.hidden = false;
      }
    });

    function isCaptiveBrowser() {
      const ua = navigator.userAgent || '';
      if (/CaptiveNetworkSupport/i.test(ua)) return true;
      if (/; wv\)/.test(ua)) return true;
      if (/Android \d+(?:\.\d+)?; K\)/i.test(ua)) return true;
      if (/iPhone|iPad|iPod/.test(ua) && storedUnifiMac()) return true;
      return false;
    }

    function handoffOpenUrl(data) {
      const code = (data.continueCode || '').toUpperCase();
      const path = code ? `/guest/continue/${code}?c=${encodeURIComponent(code)}` : '';
      if (data.browserUrl && String(data.browserUrl).startsWith('/')) {
        return `${window.location.origin}${data.browserUrl}`;
      }
      const host = window.location.hostname || '';
      const ipHost = /^\d{1,3}(?:\.\d{1,3}){3}$/.test(host);
      if (path && !ipHost) {
        return `${window.location.origin}${path}`;
      }
      return data.browserUrl || (path ? `${window.location.origin}${path}` : '#');
    }

    async function stayForInternet() {
      try {
        const res = await fetch('/guest/unifi-authorize', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
          },
          body: '{}'
        });
        if (res.ok) rememberInternetResult(await res.json());
      } catch (err) {
        sessionStorage.setItem('unifiInternetError', 'Internet access could not be turned on. Ask your host.');
      }
      window.location.href = 'welcome.html';
    }

    function rememberInternetResult(internet) {
      if (!internet) return;
      if (internet.ok) {
        sessionStorage.setItem('unifiInternetOk', '1');
        return;
      }
      if (internet.ok === false || internet.reason === 'not-configured') {
        sessionStorage.setItem('unifiInternetError', internet.error || 'Internet access is not on yet. Ask your host.');
      }
    }

    function showBrowserHandoff(url) {
      document.getElementById('heroView').hidden = true;
      document.getElementById('mainContainer').hidden = true;
      const modal = document.getElementById('registrationModal');
      modal.hidden = true;
      modal.setAttribute('aria-hidden', 'true');
      document.body.classList.remove('registration-modal-open');
      const link = document.getElementById('openBrowserLink');
      link.target = '_blank';
      link.rel = 'noopener';
      link.href = url;
      document.getElementById('browserHandoff').hidden = false;
    }

    document.getElementById('continueHereBtn').addEventListener('click', async () => {
      const error = document.getElementById('handoffError');
      error.hidden = true;
      try {
        const res = await fetch('/guest/unifi-authorize', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
          },
          body: '{}'
        });
        if (!res.ok) {
          error.textContent = await res.text();
          error.hidden = false;
          return;
        }
        rememberInternetResult(await res.json());
        window.location.href = 'welcome.html';
      } catch (err) {
        error.textContent = 'Internet access could not be turned on. Ask your host.';
        error.hidden = false;
      }
    });

    if (pendingContinueCode) {
      document.getElementById('sessionCode').value = pendingContinueCode;
      const heroCode = document.getElementById('heroSessionCode');
      if (heroCode) heroCode.value = pendingContinueCode;
      linkDeviceWithCode(pendingContinueCode).then(opened => {
        if (!opened) {
          document.getElementById('mainContainer').hidden = false;
        }
      });
    }
  