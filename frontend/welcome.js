    fetch('/guest/background').then(res => res.json()).then(data => {
      if (data.backgroundImage) {
        document.body.style.backgroundImage = `url('${data.backgroundImage}')`;
        document.body.style.backgroundSize = 'cover';
        document.body.style.backgroundPosition = 'center';
        document.body.style.backgroundRepeat = 'no-repeat';
        document.body.style.backgroundAttachment = 'fixed';
      }
    }).catch(() => {});

    let guestData = JSON.parse(localStorage.getItem('guestData')) || {};
    let permissions = guestData.permissions || {};
    const pageTitle = document.getElementById('pageTitle');
    const greeting = document.getElementById('guestGreeting');
    const smartHomeLink = document.getElementById('smartHomeLink');
    const guestNameSpan = document.getElementById('guestName');
    const checkoutInfo = document.getElementById('checkoutInfo');
    const fileInput = document.getElementById('photo');
    const fileValidation = document.getElementById('fileValidation');
    const uploadProgress = document.getElementById('uploadProgress');
    const uploadStatus = document.getElementById('uploadStatus');
    const uploadButton = document.querySelector('#uploadForm button[type="submit"]');
    const noteText = document.getElementById('guestNoteText');
    const noteStatus = document.getElementById('noteStatus');
    const saveGuestNoteBtn = document.getElementById('saveGuestNote');
    const deleteGuestNoteBtn = document.getElementById('deleteGuestNote');
    const tutorialModal = document.getElementById('tutorialModal');
    const MAX_UPLOAD_BYTES = 50 * 1024 * 1024;
    const MAX_UPLOAD_FILES = 10;
    const ALLOWED_UPLOAD_TYPES = {
      'image/jpeg': ['.jpg', '.jpeg'],
      'image/png': ['.png'],
      'image/gif': ['.gif'],
      'image/webp': ['.webp'],
      'image/heic': ['.heic'],
      'image/heif': ['.heif'],
      'video/mp4': ['.mp4'],
      'video/quicktime': ['.mov', '.qt'],
      'video/webm': ['.webm'],
      'application/pdf': ['.pdf']
    };

    function escapeHtml(text) {
      const div = document.createElement('div');
      div.textContent = text;
      return div.innerHTML;
    }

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

    function validateSelectedFiles(files) {
      const errors = [];
      const details = [];

      if (files.length > MAX_UPLOAD_FILES) {
        errors.push(`Select up to ${MAX_UPLOAD_FILES} files at a time.`);
      }

      Array.from(files).forEach(file => {
        const ext = fileExtension(file.name);
        const allowedExts = ALLOWED_UPLOAD_TYPES[file.type];
        const typeOk = Boolean(allowedExts && allowedExts.includes(ext));
        const sizeOk = file.size <= MAX_UPLOAD_BYTES;

        if (!typeOk) {
          errors.push(`${file.name}: blocked file type. Use photos, videos, HEIC/HEIF images, or PDF letters.`);
        }
        if (!sizeOk) {
          errors.push(`${file.name}: ${formatBytes(file.size)} exceeds the ${formatBytes(MAX_UPLOAD_BYTES)} per-file limit.`);
        }

        details.push({
          name: file.name,
          size: file.size,
          ok: typeOk && sizeOk,
          message: typeOk && sizeOk ? 'Ready' : 'Needs attention'
        });
      });

      return { valid: errors.length === 0, errors, details };
    }

    function renderFileValidation(result) {
      if (fileInput.files.length === 0) {
        fileValidation.innerHTML = '<span class="guest-muted">Select files to see validation details.</span>';
        return;
      }

      let html = '<ul class="guest-file-list">';
      result.details.forEach(file => {
        const tone = file.ok ? 'guest-status-ok' : 'guest-status-bad';
        html += `<li><strong>${escapeHtml(file.name)}</strong> (${formatBytes(file.size)}) - <span class="${tone}">${escapeHtml(file.message)}</span></li>`;
      });
      html += '</ul>';

      if (result.errors.length > 0) {
        html += '<div class="guest-error"><strong>Fix before uploading:</strong><ul class="guest-file-list">';
        result.errors.forEach(error => {
          html += `<li>${escapeHtml(error)}</li>`;
        });
        html += '</ul></div>';
      }

      fileValidation.innerHTML = html;
    }

    function setUploadStatus(message, isError = false) {
      uploadStatus.style.color = isError ? '#b42318' : '#1b7f37';
      uploadStatus.textContent = message;
    }

    function roomLabel() {
      return guestData.room ? `<strong>${escapeHtml(guestData.room)}</strong>` : 'your visit';
    }

    function applyGreeting(returningDevice, arrival) {
      const isReturnVisit = returningDevice && arrival !== 'new';

      if (isReturnVisit) {
        pageTitle.textContent = 'Welcome back!';
        greeting.innerHTML = guestData.room
          ? `Welcome back, ${escapeHtml(guestData.name)}! You're staying in ${roomLabel()}.`
          : `Welcome back, ${escapeHtml(guestData.name)}!`;
      } else {
        pageTitle.textContent = "We're glad you're here";
        greeting.innerHTML = guestData.room
          ? `Hi ${escapeHtml(guestData.name)}! You're staying in ${roomLabel()}.`
          : `Hi ${escapeHtml(guestData.name)}! Thanks for checking in.`;
      }

      sessionStorage.setItem('welcomeSeen', '1');
    }

    function applyPermissions() {
      document.getElementById('uploadSection').hidden = !permissions.uploadPhotos;
      document.getElementById('noteSection').hidden = !permissions.leaveGuestNote;
      document.getElementById('photosNavLink').hidden = !permissions.viewPhotoGallery;
      document.getElementById('galleryHint').hidden = !permissions.viewPhotoGallery;
      document.getElementById('linkDeviceSection').hidden = !permissions.linkDevice;
      document.getElementById('signOutFooter').hidden = permissions.signOut === false;

      const showSmartHome = permissions.smartHomeControls && guestData.dashboardUrl;
      document.getElementById('smartHomeSection').hidden = !showSmartHome;

      const uploadEventField = document.getElementById('uploadEventField');
      uploadEventField.hidden = !permissions.tagPhotosToEvent;
      if (permissions.tagPhotosToEvent && guestData.eventName) {
        document.getElementById('uploadEventName').value = guestData.eventName;
      }

      if (guestData.guestTypeName) {
        document.getElementById('guestTypeInfo').textContent = `Guest type: ${guestData.guestTypeName}`;
      }
    }

    async function loadEventsForUpload() {
      if (!permissions.tagPhotosToEvent) return;
      try {
        const res = await fetch('/guest/events');
        if (!res.ok) return;
        const events = await res.json();
        const datalist = document.getElementById('uploadEventSuggestions');
        datalist.innerHTML = '';
        events.forEach(event => {
          const opt = document.createElement('option');
          opt.value = event.name;
          datalist.appendChild(opt);
        });
      } catch (err) {
        console.error('Failed to load events:', err);
      }
    }

    function maybeShowTutorial(returningDevice, arrival) {
      const shouldShow = sessionStorage.getItem('showTutorial') === '1'
        || (!sessionStorage.getItem('tutorialSeen') && !returningDevice && arrival !== 'linked');

      sessionStorage.removeItem('showTutorial');
      sessionStorage.removeItem('guestArrival');

      if (!shouldShow) {
        return;
      }

      const tutorialList = document.getElementById('tutorialList');
      tutorialList.innerHTML = '';
      const items = [];
      if (permissions.smartHomeControls && guestData.dashboardUrl) {
        items.push('<li><strong>Smart Home</strong> — open your room dashboard for lights, climate, and other controls.</li>');
      }
      if (permissions.uploadPhotos) {
        items.push('<li><strong>Upload photos &amp; files</strong> — share vacation photos, videos, or PDF notes with your hosts.</li>');
      }
      if (permissions.leaveGuestNote) {
        items.push('<li><strong>Leave a note</strong> — type a thank-you or memory for your hosts without uploading a file.</li>');
      }
      if (permissions.viewPhotoGallery) {
        items.push('<li><strong>My Photos</strong> — review what you have uploaded and remove any mistakes.</li>');
      }
      if (permissions.linkDevice) {
        items.push('<li><strong>Link another device</strong> — generate a code so a second phone or tablet can join this stay.</li>');
      }
      items.push('<li><strong>Bookmark this page</strong> — save the portal to your home screen or bookmarks so it is easy to find again.</li>');
      tutorialList.innerHTML = items.join('');
      tutorialModal.hidden = false;
      sessionStorage.setItem('tutorialSeen', '1');
    }

    async function initWelcomePage() {
      let returningDevice = false;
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
            returningDevice = Boolean(data.returningDevice);
            guestData = data.guest;
            permissions = guestData.permissions || {};
            localStorage.setItem('guestData', JSON.stringify(guestData));
          }
        } else if (res.status === 403) {
          window.location.href = 'index.html';
          return;
        }
      } catch (err) {
        console.error('Token validation failed:', err);
      }

      if (!guestData.name) {
        window.location.href = 'index.html';
        return;
      }

      guestNameSpan.textContent = guestData.name;

      if (guestData.checkoutDate) {
        const checkout = new Date(guestData.checkoutDate);
        const isDayVisit = guestData.visitMode === 'day';
        const remainingMs = checkout - new Date();
        if (isDayVisit) {
          const hoursLeft = Math.max(1, Math.ceil(remainingMs / (1000 * 60 * 60)));
          checkoutInfo.innerHTML = `Your session is active until <strong>${checkout.toLocaleString()}</strong> (${hoursLeft} hour${hoursLeft === 1 ? '' : 's'} remaining)`;
        } else {
          const daysLeft = Math.ceil(remainingMs / (1000 * 60 * 60 * 24));
          checkoutInfo.innerHTML = `Your session is active until <strong>${checkout.toLocaleDateString()}</strong> (${daysLeft} days remaining)`;
        }
      }

      smartHomeLink.href = '/guest/home';
      applyPermissions();
      await loadEventsForUpload();

      const arrival = sessionStorage.getItem('guestArrival');
      applyGreeting(returningDevice, arrival);
      const internetStatus = document.getElementById('internetStatus');
      const internetError = sessionStorage.getItem('unifiInternetError');
      if (sessionStorage.getItem('unifiInternetOk') === '1') {
        internetStatus.textContent = 'This phone can use the internet.';
        internetStatus.hidden = false;
      } else if (internetError) {
        internetStatus.textContent = internetError;
        internetStatus.hidden = false;
      }
      sessionStorage.removeItem('unifiInternetOk');
      sessionStorage.removeItem('unifiInternetError');
      maybeShowTutorial(returningDevice, arrival);
      if (permissions.leaveGuestNote) {
        await loadGuestNote();
      }
    }

    function setNoteStatus(message, isError = false) {
      noteStatus.textContent = message;
      noteStatus.style.color = isError ? '#c0392b' : '#27ae60';
    }

    function updateNoteActions(hasNote) {
      deleteGuestNoteBtn.hidden = !hasNote;
    }

    async function loadGuestNote() {
      if (!guestData.name || !permissions.leaveGuestNote) return;
      try {
        const res = await fetch('/guest/note', {
          credentials: 'same-origin'
        });
        if (!res.ok) {
          setNoteStatus('Unable to load your note.', true);
          return;
        }
        const data = await res.json();
        noteText.value = data.note?.text || '';
        updateNoteActions(Boolean(data.note));
      } catch (err) {
        console.error('Failed to load guest note:', err);
        setNoteStatus('Unable to load your note.', true);
      }
    }

    saveGuestNoteBtn.addEventListener('click', async () => {
      if (!guestData.name) {
        setNoteStatus('Please register again before saving a note.', true);
        window.location.href = 'index.html';
        return;
      }
      const text = noteText.value.trim();
      if (!text) {
        setNoteStatus('Please enter a message before saving.', true);
        return;
      }
      saveGuestNoteBtn.disabled = true;
      deleteGuestNoteBtn.disabled = true;
      setNoteStatus('Saving...');
      try {
        const res = await fetch('/guest/note', {
          method: 'PUT',
          headers: {
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({ text })
        });
        if (res.ok) {
          setNoteStatus('Your note was saved for your hosts.');
          updateNoteActions(true);
        } else {
          setNoteStatus('Save failed: ' + (await res.text()), true);
        }
      } catch (err) {
        setNoteStatus('Save failed: ' + err.message, true);
      } finally {
        saveGuestNoteBtn.disabled = false;
        deleteGuestNoteBtn.disabled = false;
      }
    });

    deleteGuestNoteBtn.addEventListener('click', async () => {
      if (!guestData.name) return;
      if (!confirm('Delete your note for your hosts?')) return;
      saveGuestNoteBtn.disabled = true;
      deleteGuestNoteBtn.disabled = true;
      setNoteStatus('Deleting...');
      try {
        const res = await fetch('/guest/note', {
          method: 'DELETE',
          credentials: 'same-origin'
        });
        if (res.ok) {
          noteText.value = '';
          updateNoteActions(false);
          setNoteStatus('Your note was deleted.');
        } else {
          setNoteStatus('Delete failed: ' + (await res.text()), true);
        }
      } catch (err) {
        setNoteStatus('Delete failed: ' + err.message, true);
      } finally {
        saveGuestNoteBtn.disabled = false;
        deleteGuestNoteBtn.disabled = false;
      }
    });

    document.getElementById('dismissTutorial').addEventListener('click', () => {
      tutorialModal.hidden = true;
    });

    fileInput.addEventListener('change', () => {
      uploadProgress.style.display = 'none';
      uploadProgress.value = 0;
      uploadStatus.textContent = '';
      renderFileValidation(validateSelectedFiles(fileInput.files));
    });

    document.getElementById('uploadForm').addEventListener('submit', async (e) => {
      e.preventDefault();
      if (!guestData.name) {
        setUploadStatus('Please register again before uploading. Uploads require an active guest session.', true);
        window.location.href = 'index.html';
        return;
      }

      const validation = validateSelectedFiles(fileInput.files);
      renderFileValidation(validation);
      if (!validation.valid) {
        setUploadStatus('Upload blocked. Fix the listed file issues first.', true);
        return;
      }

      const formData = new FormData();
      const files = fileInput.files;
      // Append eventName before file parts. Multer reads multipart in order, and
      // destination runs before later fields are available (server also stages
      // then finalizes, but clients should still send fields first).
      if (permissions.tagPhotosToEvent) {
        const eventName = document.getElementById('uploadEventName').value.trim();
        if (eventName) formData.append('eventName', eventName);
      }
      for (let i = 0; i < files.length; i++) formData.append('photos', files[i]);

      uploadButton.disabled = true;
      uploadProgress.style.display = 'block';
      uploadProgress.value = 0;
      setUploadStatus('Uploading...');

      const xhr = new XMLHttpRequest();
      xhr.open('POST', '/upload');
      xhr.withCredentials = true;
            xhr.upload.addEventListener('progress', event => {
        if (event.lengthComputable) {
          uploadProgress.value = Math.round((event.loaded / event.total) * 100);
        }
      });
      xhr.onload = () => {
        uploadButton.disabled = false;
        uploadProgress.value = 100;
        if (xhr.status >= 200 && xhr.status < 300) {
          setUploadStatus(`Upload successful. ${files.length} file${files.length === 1 ? '' : 's'} saved.`);
          fileInput.value = '';
          renderFileValidation(validateSelectedFiles(fileInput.files));
        } else {
          setUploadStatus('Upload failed: ' + (xhr.responseText || `HTTP ${xhr.status}`), true);
        }
      };
      xhr.onerror = () => {
        uploadButton.disabled = false;
        setUploadStatus('Upload failed because the network connection was interrupted.', true);
      };
      xhr.send(formData);
    });

    document.getElementById('reset').addEventListener('click', function (e) {
      e.preventDefault();
      localStorage.removeItem('guestData');
      sessionStorage.removeItem('welcomeSeen');
      sessionStorage.removeItem('tutorialSeen');
      sessionStorage.removeItem('showTutorial');
      sessionStorage.removeItem('guestArrival');
      window.location.href = 'index.html';
    });

    document.getElementById('generateLinkCode').addEventListener('click', async () => {
      if (!guestData.name) {
        alert("Your session doesn't support device linking. Please register again.");
        return;
      }

      try {
        const res = await fetch('/guest/link-code', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({})
        });

        if (res.ok) {
          const result = await res.json();
          document.getElementById('linkCode').textContent = result.code;
          document.getElementById('linkCodeQr').innerHTML = result.qrSvg || '';
          const linkHref = result.linkPath || (
            result.linkUrl && result.linkUrl.startsWith('/')
              ? result.linkUrl
              : (result.linkUrl ? result.linkUrl.replace(/^https?:\/\/[^/]+/, '') || '/' : '')
          );
          document.getElementById('linkCodeUrl').innerHTML = linkHref
            ? `Or open <a href="${escapeHtml(linkHref)}">${escapeHtml(result.linkUrl || (window.location.origin + linkHref))}</a> on another device.`
            : '';
          const expiryEl = document.getElementById('linkCodeExpiry');
          expiryEl.textContent = result.expiresIn
            ? `Enter this code on your other device to link it. Code expires in ${result.expiresIn}.`
            : 'Enter this code on your other device to link it.';
          expiryEl.hidden = false;
          document.getElementById('linkCodeDisplay').style.display = 'block';
        } else {
          alert('Unable to generate link code: ' + (await res.text()));
        }
      } catch (err) {
        alert('Error: ' + err.message);
      }
    });

    initWelcomePage();
  