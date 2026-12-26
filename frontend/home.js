const status = document.getElementById('homeStatus');
const frame = document.getElementById('homeFrame');

async function openDashboard() {
  try {
    const res = await fetch('/guest/home-session', {
      method: 'POST',
      credentials: 'same-origin',
      headers: { 'Content-Type': 'application/json' }
    });
    if (res.status === 401 || res.status === 410 || res.status === 403) {
      window.location.href = '/index.html';
      return;
    }
    if (!res.ok) {
      const text = await res.text();
      status.textContent = text || 'Smart Home is not available for this stay.';
      return;
    }
    const data = await res.json();
    frame.src = data.embedPath || '/guest/ha';
    frame.hidden = false;
    status.hidden = true;
  } catch (err) {
    console.error('Dashboard session failed:', err);
    status.textContent = 'Unable to open Smart Home. Return to welcome and try again.';
  }
}

openDashboard();
