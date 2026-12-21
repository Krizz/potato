export const examples = [
  {
    id: 'uber-eats', prompt: 'Install Uber Eats on my Android phone and order food',
    layout: 'answer', title: 'Uber Eats installed', subtitle: 'Android · Demo',
    text: 'Margherita pizza · €14.90', detail: 'Delivery in 25–35 min. Fees included.',
    choices: ['Cancel', 'Place order'], demoResult: 'No order was placed.'
  },
  {
    id: 'flights', prompt: 'Compare Friday flights to Rome under €150.',
    layout: 'comparison', title: 'Tallinn → Rome', subtitle: 'Friday',
    items: [
      { label: '07:25 – 09:50', value: '€129', detail: 'Nonstop · 3h 25m' },
      { label: '10:20 – 14:55', value: '€108', detail: '1 stop in Warsaw · 5h 35m' },
      { label: '15:00 – 20:05', value: '€142', detail: '1 stop in Helsinki · 6h 05m' }
    ]
  },
  {
    id: 'wolt', prompt: 'Show me La Mesa’s menu on Wolt.',
    layout: 'menu', title: 'La Mesa', subtitle: 'Wolt',
    items: [
      { label: 'Chicken tacos', value: '€9.50', detail: 'Three corn tortillas with grilled chicken, salsa verde and lime.' },
      { label: 'Beef burrito', value: '€11.90', detail: 'Slow-cooked beef, rice, black beans and pico de gallo in a flour tortilla.' },
      { label: 'Veggie bowl', value: '€8.90', detail: 'Roasted peppers, sweet corn, avocado and black beans over cilantro rice.' },
      { label: 'Churros', value: '€5.50', detail: 'Four cinnamon sugar churros with warm chocolate sauce.' }
    ]
  },
  {
    id: 'translation', prompt: 'How do I ask for a table for two in Italian?',
    layout: 'answer', title: 'English → Italian', subtitle: 'Translation',
    text: 'Un tavolo per due, per favore.', detail: 'A table for two, please.', copy: true
  },
  {
    id: 'android', prompt: 'Open walking directions to my hotel on my Android.',
    layout: 'answer', title: 'Hotel Aurora', subtitle: 'Maps on Android',
    text: '12 min walk', detail: 'Directions are open on your phone. The route is 900 m via Via del Corso.'
  },
  {
    id: 'inbox', prompt: 'Which emails do I need to answer today?',
    layout: 'list', title: 'Needs a reply', subtitle: 'Inbox',
    items: [
      { label: 'Mia · Print proofs', value: '11 AM', detail: 'Approve the cover before it goes to print.' },
      { label: 'Sam · Dinner booking', value: '3 PM', detail: 'Confirm the headcount for Friday.' }
    ]
  },
  {
    id: 'calendar', prompt: 'Find half an hour for me and Mia tomorrow.',
    layout: 'answer', title: 'You and Mia', subtitle: 'Tomorrow',
    text: '2:00 – 2:30 PM', detail: 'You’re both free after lunch. Your next call starts at 3.'
  },
  {
    id: 'notes', prompt: 'Turn these meeting notes into a checklist.',
    layout: 'steps', title: 'Before the launch', subtitle: 'From Notes',
    items: [
      { label: 'Send Mia the final screenshots.' },
      { label: 'Test the installer on a second Mac.' },
      { label: 'Publish the release notes on Friday.' }
    ]
  },
  {
    id: 'draft', prompt: 'Draft a friendly reply asking to move this call to Friday.',
    layout: 'answer', title: 'Reply to Sam', subtitle: 'Draft',
    text: 'Hey Sam, could we move our call to Friday? Same time works for me.', copy: true
  },
  {
    id: 'sales', prompt: 'Which store grew the most in this spreadsheet?',
    layout: 'comparison', title: 'Weekly sales', subtitle: 'vs. last week',
    items: [
      { label: 'Tallinn', value: '+18%', detail: '€10,000 → €11,800' },
      { label: 'Riga', value: '+8%', detail: '€7,500 → €8,100' },
      { label: 'Helsinki', value: '−3%', detail: '€9,000 → €8,730' }
    ]
  },
  {
    id: 'seat', prompt: 'Show me the gate and seat on my boarding pass.',
    layout: 'media', title: 'Boarding pass', subtitle: 'From Mail',
    text: 'Tallinn → Rome', detail: 'Gate 6 · Boarding at 06:55', seat: '12A', position: 'Window'
  },
  {
    id: 'delivery', prompt: 'Which of these headphones can get here by Friday?',
    layout: 'comparison', title: 'Delivery by Friday', subtitle: '2 options',
    items: [
      { label: 'Sound One', value: '€89', detail: 'Friday · Free delivery' },
      { label: 'Studio Mini', value: '€104', detail: 'Tomorrow · Express shipping included' }
    ]
  },
  {
    id: 'dinner', prompt: 'Find a table for two within a ten-minute walk.',
    layout: 'list', title: 'Dinner nearby', subtitle: 'Tonight · 2 people',
    items: [
      { label: 'Olive', value: '7:30 PM', detail: 'Italian · 3 min walk' },
      { label: 'La Mesa', value: '7:45 PM', detail: 'Mexican · 5 min walk' },
      { label: 'Kumo', value: '8:00 PM', detail: 'Japanese · 9 min walk' }
    ]
  },
  {
    id: 'receipts', prompt: 'Add up the receipts in this folder.',
    layout: 'list', title: '€328.40 total', subtitle: '14 receipts',
    items: [
      { label: 'Hotel', value: '€192.00' },
      { label: 'Meals', value: '€94.60' },
      { label: 'Transport', value: '€41.80' }
    ]
  },
  {
    id: 'schedule', prompt: 'What’s on my calendar before lunch?',
    layout: 'list', title: 'This morning', subtitle: 'Calendar',
    items: [
      { label: 'Team check-in', value: '9:15 AM', detail: '15 min · Video call' },
      { label: 'Design review', value: '10 AM', detail: '45 min · Room 3' },
      { label: 'Call with Mia', value: '11:30 AM', detail: '20 min · Phone' }
    ]
  },
  {
    id: 'event', prompt: 'Add the concert from this email to my calendar.',
    layout: 'answer', title: 'Added to Calendar', subtitle: 'From Mail',
    text: 'Jazz in the garden', detail: 'Friday at 8 PM · Doors open at 7:30 PM.'
  },
  {
    id: 'formula', prompt: 'Give me a formula to total the paid invoices in this sheet.',
    layout: 'code', title: 'Paid invoices', subtitle: 'Google Sheets',
    text: '=SUMIF(C2:C,"Paid",D2:D)', detail: 'Column C holds the status and D holds the amount.', copy: true
  },
  {
    id: 'message', prompt: 'Text Mia that I’m running ten minutes late.',
    layout: 'answer', title: 'Send to Mia?', subtitle: 'Messages · Demo',
    text: 'Hey Mia, I’m running ten minutes late. See you soon!',
    choices: ['Cancel', 'Send'], demoResult: 'No message was sent.'
  },
  {
    id: 'pairing', prompt: 'How do I connect my Android over Wi-Fi?',
    layout: 'steps', title: 'Pair over Wi-Fi', subtitle: 'Android',
    items: [
      { label: 'Join the same Wi-Fi on both devices.' },
      { label: 'In Developer options, turn on Wireless debugging and open it.' },
      { label: 'Tap “Pair device with QR code” and scan the code on your Mac.' }
    ]
  },
  {
    id: 'rome', prompt: 'Find a few sights in Rome I can read about on the flight.',
    layout: 'list', title: 'A day in Rome', subtitle: 'Reading list',
    items: [
      { label: 'The Colosseum', url: 'https://en.wikipedia.org/wiki/Colosseum' },
      { label: 'The Roman Forum', url: 'https://en.wikipedia.org/wiki/Roman_Forum' },
      { label: 'The Pantheon', url: 'https://en.wikipedia.org/wiki/Pantheon,_Rome' },
      { label: 'Trevi Fountain', url: 'https://en.wikipedia.org/wiki/Trevi_Fountain' },
      { label: 'The Spanish Steps', url: 'https://en.wikipedia.org/wiki/Spanish_Steps' }
    ]
  },
  {
    id: 'terminal', prompt: 'Show me the Terminal command to zip my Photos folder.',
    layout: 'code', title: 'Compress a folder', subtitle: 'Terminal',
    text: 'ditto -c -k --keepParent "Photos" "Photos.zip"', detail: 'Run this from the folder that contains Photos.', copy: true
  },
  {
    id: 'orders', prompt: 'Check the tracking links in these emails.',
    layout: 'list', title: 'Your deliveries', subtitle: 'From Mail',
    items: [
      { label: 'Laptop stand', value: 'Today', detail: 'Out for delivery · 2–4 PM' },
      { label: 'USB-C hub', value: 'Friday', detail: 'In transit · Arrived at the local depot' }
    ]
  },
  {
    id: 'split', prompt: 'Split this dinner bill four ways with a 10% tip.',
    layout: 'answer', title: 'Dinner for four', subtitle: 'Split evenly',
    text: '€24.20 each', detail: '€88.00 plus €8.80 tip comes to €96.80.'
  },
  {
    id: 'keynote', prompt: 'Start my Keynote presentation from the first slide.',
    layout: 'answer', title: 'Keynote', subtitle: 'Full screen',
    text: 'Slide 1 of 12', detail: 'The presentation is full screen on your Mac.'
  },
  {
    id: 'tabs', prompt: 'Which of my open tabs has the cheapest room?',
    layout: 'comparison', title: 'Hotels in Rome', subtitle: '2 nights',
    items: [
      { label: 'Casa Verde', value: '€196', detail: '€98 a night · Nonrefundable' },
      { label: 'Hotel Aurora', value: '€214', detail: '€107 a night · Free cancellation' }
    ]
  },
  {
    id: 'mac', prompt: 'Put my notes and this PDF side by side.',
    layout: 'answer', title: 'Windows arranged', subtitle: 'Mac',
    text: 'Notes on the left', detail: 'The PDF is open in Preview on the right.'
  },
  {
    id: 'potato', prompt: 'Come up with a better app name than potato.',
    layout: 'answer', title: 'potato is already perfect.',
    text: 'I live in your menu bar. Where else would you put a side dish?'
  }
];
