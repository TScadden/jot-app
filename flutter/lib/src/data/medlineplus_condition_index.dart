// Condition and symptom names (and alternate names) from MedlinePlus.gov.
// Source: https://medlineplus.gov/xml.html
// English Health Topics export, 2026-12-19; 652 filtered topics.
// Export ZIP SHA-256:
// 4b69ce9fea96fb8e070e2585ac9c65fabaf95cfb8028f5806a743a80557af867
// Only condition/symptom names and synonyms; no clinical or treatment text.

const medlinePlusConditionIndex = r'''
Abdominal Pain|Bellyache
Abscess
Acne|Pimples|Zits
Acoustic Neuroma|Acoustic neurilemmoma|Acoustic neurinoma|Auditory tumor|Vestibular schwannoma
Acute Bronchitis|Chest cold
Acute Flaccid Myelitis|AFM
Acute Lymphocytic Leukemia|Acute lymphoblastic leukemia|ALL
Acute Myeloid Leukemia|Acute myelogenous leukemia|AML|ANLL
Addison Disease|Adrenocortical hypofunction|Hypocortisolism|Primary adrenal insufficiency
Adhesions|Abdominal adhesions
Adrenal Gland Cancer
Adrenal Gland Disorders
Allergy|Hypersensitivity
Alpha-1 Antitrypsin Deficiency|AATD|Alpha-1|Inherited emphysema
Alzheimer's Disease|AD
Amblyopia|Lazy eye
Amino Acid Metabolism Disorders
Amyloidosis
Amyotrophic Lateral Sclerosis|ALS|Lou Gehrig's disease
Anal Cancer
Anal Disorders|Anorectal diseases
Anaphylaxis|Anaphylactic shock
Anemia|Iron poor blood
Aneurysms
Angina|Angina Pectoris
Animal Bites|Cat bites|Dog bites
Ankle Injuries and Disorders
Ankylosing Spondylitis|Rheumatoid spondylitis
Anthrax
Anxiety
Aortic Aneurysm
Aphasia
Aplastic Anemia
Appendicitis
Arm Injuries and Disorders
Arrhythmia|Irregular heartbeat
Arteriovenous Malformations|AVM
Arthritis|Joint inflammation
Aspergillosis
Asthma
Asthma in Children|Childhood asthma|Pediatric asthma
Ataxia Telangiectasia
Atherosclerosis|Arteriosclerosis
Athlete's Foot|Tinea pedis
Atrial Fibrillation|AF|AFib
Attention Deficit Hyperactivity Disorder|ADHD
Autism Spectrum Disorder|ASD|Pervasive developmental disorder (PDD)
Autoimmune Diseases
Autonomic Nervous System Disorders|Dysautonomia
Back Injuries
Back Pain|Backache|Lumbago
Bacterial Infections
Bad Breath|Halitosis
Balance Problems
Barotrauma
Bed Bugs
Behcet's Syndrome|Behcet's disease
Bell's Palsy
Benign Tumors|Benign neoplasms|Noncancerous tumors
Bile Duct Cancer|Cholangiocarcinoma
Bile Duct Diseases
Bipolar Disorder|Manic depression|Manic-depressive illness
Bird Flu|Avian flu|Avian influenza|H5N1|H7N9
Birth Defects
Birthmarks|Congenital nevus
Bladder Cancer
Bladder Diseases
Bleeding|Hematoma|Hemorrhage
Bleeding Disorders|Clotting disorders
Blisters|Bulla|Vesicle
Blood Clots|Hypercoagulability
Blood Disorders|Hematologic diseases
Body Lice
Bone Cancer
Bone Diseases
Bone Infections
Bone Marrow Diseases
Botulism
Bowel Incontinence|Encopresis|Fecal incontinence|Stool soiling
Brachial Plexus Injuries
Brain Aneurysm|Berry aneurysm|Cerebral aneurysm|Intracranial aneurysm
Brain Diseases
Brain Malformations|Cephalic disorders
Brain Tumors
Breast Cancer
Breast Diseases
Breathing Problems|Dyspnea|Shortness of breath
Bronchial Disorders
Bruises|Contusions|Ecchymoses
Burns
Bursitis
C. diff Infections|Clostridioides difficile infections|Clostridium difficile Infections|Clostridium enterocolitis|Pseudomembranous colitis
Campylobacter Infections
Cancer|Carcinoma|Malignancy|Neoplasms|Tumor
Cancer in Children
Canker Sores|Aphthous ulcers
Carbohydrate Metabolism Disorders
Carcinoid Tumors
Cardiomyopathy|Arrhythmogenic right ventricular cardiomyopathy|Dilated cardiomyopathy|Hypertrophic cardiomyopathy|Myocardiopathy|Restrictive cardiomyopathy
Carotid Artery Disease
Carpal Tunnel Syndrome|Median nerve entrapment
Cartilage Disorders
Cat Scratch Disease|Cat scratch fever|CSD
Cataract
Celiac Disease|Celiac sprue|Gluten-sensitive enteropathy|Nontropical sprue
Cellulitis
Cerebellar Disorders
Cerebral Palsy|CP
Cervical Cancer
Cervix Disorders
Chagas Disease|American trypanosomiasis|South American trypanosomiasis
Charcot-Marie-Tooth Disease|Hereditary motor and sensory neuropathy|Peroneal muscular atrophy
Chest Injuries and Disorders
Chest Pain
Chiari Malformation|Arnold-Chiari Malformation
Chickenpox|Varicella
Chikungunya
Child Behavior Disorders|Conduct disorders
Childhood Brain Tumors
Childhood Leukemia
Chlamydia Infections
Choking
Cholera
Chronic Bronchitis
Chronic Kidney Disease|CKD
Chronic Lymphocytic Leukemia|CLL
Chronic Myeloid Leukemia|Chronic granulocytic leukemia|Chronic myelogenous leukemia|CML
Chronic Pain
Cirrhosis
Cleft Lip and Palate
Cold Sores|Fever blisters|Oral herpes
Collapsed Lung
Colonic Diseases|Large intestine diseases
Colonic Polyps|Colon polyps|Colorectal polyps
Color Blindness
Colorectal Cancer|Colon cancer|Rectal cancer
Coma
Common Cold
Complex Regional Pain Syndrome|Causalgia|CRPS|Reflex sympathetic dystrophy
Compulsive Gambling|Gambling addiction
Concussion|Brain concussion
Congenital Heart Defects
Connective Tissue Disorders
Constipation
COPD|Chronic obstructive pulmonary disease
Corneal Disorders
Corns and Calluses
Coronary Artery Disease|CAD|Coronary arteriosclerosis|Coronary atherosclerosis|Coronary heart disease
Cough
COVID-19 (Coronavirus Disease 2019)|Coronavirus|COVID-19
Craniofacial Abnormalities
Creutzfeldt-Jakob Disease|CJD
Crohn's Disease|Regional enteritis|Regional ileitis
Croup|Spasmodic croup|Viral croup
Cryptosporidiosis|Crypto
Cushing Syndrome|Hypercortisolism
Cystic Fibrosis|CF
Cytomegalovirus Infections|CMV
Dandruff, Cradle Cap, and Other Scalp Conditions|Seborrhea|Seborrheic Dermatitis
Deep Vein Thrombosis|DVT
Degenerative Nerve Diseases|Neurodegenerative diseases
Dehydration
Delirium
Dementia|Senility
Dengue|Break-bone fever|Dengue fever
Depression|Clinical depression|Dysthymic disorder|Major depressive disorder|Unipolar depression
Developmental Disabilities
Diabetes|Diabetes mellitus|DM
Diabetes and Kidney Disease|Diabetic kidney problems|Diabetic nephropathy
Diabetes and Pregnancy|Gestational diabetes
Diabetes Complications|Diabetic complications
Diabetes in Children and Teens
Diabetes Insipidus|DI
Diabetes Type 1|Insulin-dependent diabetes|Juvenile diabetes|Type I diabetes
Diabetes Type 2|Type 2 Diabetes
Diabetic Eye Problems|Diabetic retinopathy
Diabetic Foot
Diabetic Heart Disease
Diabetic Nerve Problems|Diabetic neuropathy
Diarrhea|Dysentery|The runs
Digestive Diseases|Gastrointestinal diseases
Diphtheria
Dislocated Shoulder
Dislocations
Diverticulosis and Diverticulitis|Diverticular disease
Dizziness and Vertigo
Down Syndrome|Trisomy 21
Dry Mouth|Xerostomia
Dwarfism|Little person
Dystonia
E. coli Infections|Escherichia coli
Ear Disorders
Ear Infections|Otitis media
Eating Disorders|Anorexia nervosa|Binge eating disorder|Bulimia
Ebola|Ebola disease|Ebola hemorrhagic fever|Ebola virus disease
Ectopic Pregnancy|Tubal pregnancy
Eczema|Atopic dermatitis
Edema|Dropsy|Swelling
Ehlers-Danlos Syndrome|Cutis elastica|EDS
Elbow Injuries and Disorders
Electrical Injuries|Electric shock|Electrical burn
Emphysema|Pulmonary emphysema
Encephalitis
Endocarditis
Endocrine Diseases
Endometriosis|Endo
Enlarged Prostate (BPH)|Benign prostatic hyperplasia
Eosinophilic Disorders|Eosinophilia
Eosinophilic Esophagitis|EoE
Epilepsy
Erectile Dysfunction|ED|Impotence
Esophageal Cancer
Esophagus Disorders
Eye Cancer
Eye Diseases
Eye Infections
Eye Injuries
Eye Movement Disorders
Eyelid Disorders
Facial Injuries and Disorders
Fainting|Syncope
Fatigue|Tiredness|Weariness
Female Infertility
Fetal Alcohol Spectrum Disorders|FASD
Fever|Pyrexia
Fibromyalgia|Fibro|FMS
Fifth Disease|Erythema infectiosum|Parvovirus B19 infection
Finger Injuries and Disorders
Fistulas
Flu|Grippe|Influenza|Seasonal flu
Food Allergy
Foodborne Illness|Food Poisoning
Foot Injuries and Disorders
Foreign Bodies
Fractures|Broken bone
Fragile X Syndrome|FRAXA|FXS
Friedreich Ataxia
Frostbite
Fungal Infections|Mycoses
G6PD Deficiency|Glucose-6-phosphate dehydrogenase deficiency
Gallbladder Cancer
Gallbladder Diseases
Gallstones|Cholelithiasis
Gangrene
Gas|Belch|Burp|Eructation|Flatulence|Flatus
Gastroenteritis|Stomach flu
Gastrointestinal Bleeding|GI bleeding
Gaucher Disease
Genetic Brain Disorders|Inborn genetic brain disorders
Genetic Disorders
Genital Herpes|Herpes genitalis
Genital Warts|Condylomata acuminata|Venereal warts
GERD|Gastroesophageal reflux disease
Giant Cell Arteritis|Cranial arteritis|Temporal arteritis
Giardia Infections
Glaucoma
Gluten Sensitivity|Gluten Intolerance
Gonorrhea|The clap
Gout|Gouty arthritis
Granulomatosis with Polyangiitis|GPA|Wegener's Granulomatosis
Growth Disorders
Guillain-Barre Syndrome|Acute idiopathic polyneuritis|Acute inflammatory polyneuropathy|Infectious polyneuritis|Landry-Guillain-Barre syndrome
Gum Disease|Periodontal disease
H1N1 Flu (Swine Flu)|Swine flu
Haemophilus Infections
Hair Loss|Alopecia
Hair Problems
Hand Injuries and Disorders
Hantavirus Infections|Hanta virus|HPS
Hay Fever|Pollen allergy
Head and Neck Cancer
Head Injuries|Cranial injuries|Skull fractures|Skull injuries
Head Lice|Pediculosis
Headache
Health Problems in Pregnancy
Hearing Disorders and Deafness|Hearing loss|Presbycusis
Hearing Problems in Children
Heart Attack|MI|Myocardial infarction
Heart Disease in Women
Heart Diseases|Cardiac diseases
Heart Failure|Cardiac failure|CHF|Congestive heart failure|Left-sided heart failure|Right-sided heart failure
Heart Valve Diseases|Valvular heart disease
Heartburn|Acid indigestion|Pyrosis
Heat Illness|Heat exhaustion|Heat stroke|Sunstroke
Heel Injuries and Disorders
Helicobacter pylori Infections|H. pylori infections
Hemochromatosis|Iron overload disease
Hemophilia|Christmas disease|Factor IX deficiency|Factor VIII deficiency
Hemorrhagic Fevers|VHFs
Hemorrhagic Stroke|Intracerebral Hemorrhage|Subarachnoid Hemorrhage
Hemorrhoids|Piles
Hepatitis
Hepatitis A|HAV
Hepatitis B|HBV
Hepatitis C|HCV
Hernia|Enterocele
Herniated Disk|Bulging disk|Compressed disk|Herniated intervertebral disk|Herniated nucleus pulposus|Prolapsed disk|Ruptured disk|Slipped disk
Herpes Simplex|HSV
Hiatal Hernia
Hiccups|Hiccough
Hidradenitis Suppurativa|Acne inversa|Suppurative hidradenitis
High Blood Pressure|Benign essential hypertension|Essential hypertension|HBP|HTN|Hypertension
High Blood Pressure in Pregnancy
High Cholesterol in Children and Teens
Hip Injuries and Disorders
Histoplasmosis
HIV|Acquired immunodeficiency syndrome|AIDS|Human immunodeficiency virus
HIV and Infections|AIDS-related opportunistic infections|OIs
HIV and Pregnancy
HIV in Women
Hives|Urticaria
Hodgkin Lymphoma|Hodgkin Disease
How to Prevent Diabetes
How to Prevent Heart Disease
How to Prevent High Blood Pressure|Lowering high blood pressure
HPV|Human papillomavirus
Huntington's Disease|HD|Huntington's chorea
Hydrocephalus|Water on the brain
Hyperglycemia|High blood glucose|High blood sugar
Hyperthyroidism|Overactive thyroid
Hypoglycemia|Low blood sugar
Hypothermia|Cold-related illness
Hypothyroidism|Underactive thyroid
Immune System and Disorders
Impetigo
Indigestion|Dyspepsia|Upset stomach
Infections and Pregnancy
Infectious Arthritis|Septic arthritis
Infectious Diseases|Communicable diseases
Infectious Mononucleosis|Glandular fever|Kissing disease|Mono|Mononucleosis
Infertility|Sterility
Inhalation Injuries
Insect Bites and Stings|Bug bites
Insomnia
Interstitial Cystitis|Bladder pain syndrome|IC|Painful bladder syndrome|PBS
Interstitial Lung Diseases
Intestinal Cancer|Duodenal cancer|Ileal cancer|Jejunal cancer|Small intestine cancer
Intestinal Obstruction|Bowel obstruction
Irritable Bowel Syndrome|IBS|Irritable colon
Ischemic Stroke|Embolic Stroke|Thrombotic stroke
Itching|Pruritus
Jaundice|Icterus
Jaw Injuries and Disorders
Joint Disorders
Juvenile Arthritis|Childhood arthritis|JRA|Juvenile idiopathic arthritis|Still's disease
Kaposi Sarcoma|KS
Kawasaki Disease|Mucocutaneous lymph node syndrome
Kidney Cancer|Hypernephroma|Renal cancer
Kidney Cysts
Kidney Diseases|Renal diseases
Kidney Failure|End-stage renal disease|ESRD|Renal failure
Kidney Stones|Nephrolithiasis
Klinefelter Syndrome|XXY male
Knee Injuries and Disorders
Lactose Intolerance|Dairy product intolerance|Lactase deficiency|Milk intolerance
Latex Allergy
Learning Disabilities|Learning differences|Learning disorders
Leg Injuries and Disorders
Legionnaires' Disease|Legionellosis
Leishmaniasis|Kala-azar
Leukemia
Leukodystrophies
Lewy Body Dementia|Dementia with Lewy bodies|LBD|Lewy body disease|Parkinson's disease dementia
Limb Loss
Lipid Metabolism Disorders
Listeria Infections|Listeriosis
Liver Cancer|Hepatocellular carcinoma
Liver Diseases|Hepatic diseases
Long COVID|Chronic COVID|Long-haul COVID|Long-term effects of COVID|Post-acute COVID-19|Post-acute sequelae of SARS-CoV-2 (PASC)|Post-COVID Conditions
Low Blood Pressure|Hypotension|LBP
Lung Cancer|Bronchogenic carcinoma
Lung Diseases
Lupus|Discoid lupus|SLE|Subacute cutaneous lupus|Systemic lupus erythematosus
Lyme Disease|Borreliosis
Lymphatic Diseases
Lymphedema|Lymphatic obstruction
Lymphoma|Non-Hodgkin lymphoma
Macular Degeneration|Age-related macular degeneration|AMD
Malabsorption Syndromes
Malaria
Male Breast Cancer
Male Infertility
Marfan Syndrome
Measles|Rubeola
Melanoma
Meniere's Disease
Meningitis|Spinal meningitis
Meningococcal Disease|Meningococcal Infections
Menopause|Change of life
Mental Disorders|Mental illness
Mesothelioma|Malignant mesothelioma
Metabolic Disorders
Metabolic Syndrome|Insulin resistance syndrome|Metabolic syndrome X
Migraine
Mild Cognitive Impairment|MCI
Miscarriage|Spontaneous abortion
Mitochondrial Diseases
Mitral Valve Prolapse|Barlow's syndrome|Floppy valve syndrome|MVP
Moles|Nevus
Mood Disorders
Mosquito Bites
Motion Sickness|Airsickness|Carsickness|Seasickness
Mouth Disorders
Movement Disorders
Mpox|Monkeypox
MRSA|Methicillin-resistant Staphylococcus aureus
Multiple Myeloma|Plasma-cell myeloma
Multiple Sclerosis|MS
Mumps
Muscle Cramps|Charley horse
Muscle Disorders|Myopathy
Muscular Dystrophy|MD
Myalgic Encephalomyelitis/Chronic Fatigue Syndrome|CFS|Chronic fatigue syndrome|ME/CFS|Myalgic encephalomyelitis|SEID|Systemic exertion intolerance disease
Myasthenia Gravis
Mycobacterial Infections
Myelodysplastic Syndromes|MDS
Myositis
Nail Diseases
Nasal Cancer|Cancer of the nasal cavity|Cancer of the paranasal sinus
Nausea and Vomiting|Emesis
Neck Injuries and Disorders
Neural Tube Defects
Neuroblastoma
Neurofibromatosis|Recklinghausen's disease|von Recklinghausen's disease
Neurologic Diseases|Nervous system diseases
Neuromuscular Disorders
Norovirus Infections|Norwalk virus infections
Nose Injuries and Disorders|Nasal disorders
Obesity
Obesity in Children
Obsessive-Compulsive Disorder|OCD
Older Adult Mental Health|Senior mental health
Optic Nerve Disorders
Oral Cancer
Osteoarthritis|Degenerative joint disease|OA|Osteoarthrosis
Osteogenesis Imperfecta|Brittle bone disease|OI
Osteonecrosis|Aseptic necrosis|Avascular necrosis|Ischemic necrosis
Osteoporosis
Ovarian Cancer
Ovarian Cysts
Ovarian Disorders
Overactive Bladder
Paget's Disease of Bone|Osteitis deformans
Pain
Pancreatic Cancer
Pancreatic Diseases
Pancreatitis
Panic Disorder
Paralysis|Hemiplegia|Palsy|Paraplegia|Quadriplegia
Parasitic Diseases
Parathyroid Disorders
Parkinson's Disease|Paralysis agitans|Shaking palsy
Pelvic Floor Disorders|Cystocele|Enterocele|Pelvic prolapse|Rectocele
Pelvic Inflammatory Disease|PID
Pelvic Pain
Pemphigus
Penis Disorders|Penile disorders
Peptic Ulcer|Duodenal ulcer|Gastric ulcer|Stomach ulcer|Ulcer
Pericardial Disorders
Period Pain|Dysmenorrhea|Menstrual cramps|Menstrual pain
Peripheral Arterial Disease|PAD
Peripheral Nerve Disorders|Neuritis|Peripheral neuritis|Peripheral neuropathy
Peritoneal Disorders
Personality Disorders
Phenylketonuria|PKU
Pheochromocytoma
Phobias
Pink Eye|Conjunctivitis
Pinworms|Enterobiasis|Oxyuriasis|Seatworm infection|Threadworm infection
Pituitary Disorders
Pituitary Tumors
Plague|Bubonic plague|Pneumonic plague
Platelet Disorders|Thrombocyte disorders
Pleural Disorders
Pneumococcal Infections|Streptococcus pneumoniae infections
Pneumocystis Infections
Pneumonia|Bronchopneumonia
Poison Ivy, Oak, and Sumac|Ivy poison|Rhus dermatitis|Toxicodendron dermatitis
Polio and Post-Polio Syndrome|Infantile paralysis|Poliomyelitis|PPS
Polycystic Ovary Syndrome|PCOS|Stein-Leventhal Syndrome
Polymyalgia Rheumatica
Porphyria
Post-Traumatic Stress Disorder|PTSD
Postpartum Depression|Post-pregnancy depression
Prader-Willi Syndrome|PWS
Prediabetes
Premenstrual Syndrome|PMS
Pressure Sores|Bed sores|Decubitus ulcers|Pressure ulcers
Preterm Labor|Early Labor|Premature Birth|Premature Labor|Preterm Birth
Primary Ovarian Insufficiency|Ovarian insufficiency|POF|POI|Premature ovarian failure
Progressive Supranuclear Palsy|PSP|Richardson-Steele-Olszewski syndrome|Steele-Richardson-Olszewski syndrome
Prostate Cancer
Prostate Diseases
Psoriasis
Psoriatic Arthritis
Psychotic Disorders|Psychoses
Pubic Lice|Crabs
Pulmonary Embolism|Blood clots in the lung
Pulmonary Fibrosis|Idiopathic pulmonary fibrosis|IPF
Pulmonary Hypertension|Pulmonary arterial hypertension
Rabies|Hydrophobia
Rare Diseases
Rashes|Dermatitis|Skin rash
Raynaud Phenomenon|Raynaud's disease|Raynaud's syndrome
Rectal Disorders
Reflux in Children|GER in Children|GERD in Children
Reflux in Infants|GER in Infants|GERD in infants|Pediatric Gastroesophageal Reflux
Refractive Errors|Farsightedness|Hyperopia|Myopia|Nearsightedness
Respiratory Failure
Respiratory Syncytial Virus Infections|RSV
Restless Legs|RLS|Willis-Ekbom Disease
Retinal Detachment
Retinal Disorders
Rett Syndrome
Reye Syndrome
Rh Incompatibility
Rheumatoid Arthritis|RA
Rickets|Rachitis
Rosacea|Acne rosacea
Rotator Cuff Injuries
Rotavirus Infections
Rubella|German measles|Three day measles
Salivary Gland Cancer
Salivary Gland Disorders
Salmonella Infections
Sarcoidosis
Scabies
Scars|Cicatrix|Keloid scar
Schizophrenia
Sciatica
Scleroderma|Circumscribed scleroderma|Dermatosclerosis|Systemic sclerosis
Scoliosis
Seasonal Affective Disorder|Major depressive disorder with seasonal pattern|SAD|Seasonal depression|Seasonal mood disorder
Seizures
Self-Harm|Self-injury
Sepsis
Sexual Problems in Men
Sexual Problems in Women
Sexually Transmitted Infections|Sexually transmitted diseases|STDs|STIs|Venereal disease
Shingles|Herpes zoster
Shock
Shoulder Injuries and Disorders
Sickle Cell Disease|Hemoglobin SS disease|Sickle cell anemia
Sinusitis
Sjögren's Disease|Sjögren's syndrome
Skin Cancer
Skin Conditions|Cutaneous disorders|Dermatologic disorders
Skin Infections
Skin Pigmentation Disorders|Hyperpigmentation|Hypopigmentation
Sleep Apnea|Sleep-disordered breathing
Sleep Disorders
Small Intestine Disorders
Smallpox
Snoring
Soft Tissue Sarcoma
Sore Throat|Pharyngitis
Speech and Communication Disorders|Communication disorders
Speech and Language Problems in Children
Spider Bites
Spina Bifida|Cleft spine|Open spine
Spinal Cord Diseases
Spinal Cord Injuries
Spinal Muscular Atrophy|SMA
Spinal Stenosis
Spine Injuries and Disorders
Spleen Diseases|Splenic diseases
Sports Injuries
Sprains and Strains
Staphylococcal Infections|Staph
Steatotic Liver Disease|Alcohol-associated liver disease|Alcoholic fatty liver disease|ALD|Fatty Liver Disease|MASLD|Metabolic dysfunction-associated steatotic liver disease|NAFLD|Nonalcoholic fatty liver disease|SLD
Stillbirth
Stomach Cancer|Gastric cancer
Stomach Disorders|Gastric disorders
Streptococcal Infections|Strep
Stress|Psychological stress
Stroke|Brain attack|Cerebrovascular Accident|CVA
Stuttering|Stammering
Sudden Cardiac Arrest|Cardiac arrest|SCA
Suicide
Swallowing Disorders|Dysphagia
Syphilis
Syringomyelia
Tailbone Disorders|Coccyx disorders
Taste and Smell Disorders
Tay-Sachs Disease
Teen Depression
Temporomandibular Disorders|Temporomandibular joint dysfunction|TMD|TMJ disorders
Tendinitis|Tendonitis
Testicular Cancer
Testicular Disorders
Tetanus
Thalassemia|Cooley's anemia|Mediterranean anemia
Thoracic Outlet Syndrome|TOS
Throat Cancer|Hypopharyngeal cancer|Laryngeal cancer|Laryngopharyngeal cancer|Nasopharyngeal cancer|Oropharyngeal cancer|Pharyngeal cancer
Throat Disorders|Pharyngeal disorders
Thymus Cancer|Thymoma
Thyroid Cancer
Thyroid Diseases
Tick Bites
Tinea Infections|Ringworm
Tinnitus
Toe Injuries and Disorders
Tongue Disorders
Tonsillitis|Tonsil Inflammation
Tooth Decay|Cavities|Dental caries
Tooth Disorders
Tourette Syndrome
Toxoplasmosis
Tracheal Disorders|Windpipe disorders
Transient Ischemic Attack|Mini-stroke|TIA
Traumatic Brain Injury|Acquired brain injury|TBI
Tremor
Trichomoniasis|Trich
Trigeminal Neuralgia|Tic douloureux|TN
Tuberculosis|TB
Tuberous Sclerosis|TSC|Tuberous sclerosis complex
Tumors and Pregnancy
Turner Syndrome
Ulcerative Colitis|Colitis|Distal colitis|Pancolitis|Ulcerative proctitis
Ureteral Disorders
Urethral Disorders
Urinary Incontinence|Bladder control problems
Urinary Tract Infections|UTI
Usher Syndrome
Uterine Cancer|Endometrial cancer
Uterine Diseases
Uterine Fibroids|Fibroids|Uterine leiomyomata
Vaginal Bleeding|Dysfunctional Uterine Bleeding|Uterine Bleeding
Vaginal Cancer
Vaginal Diseases
Vaginitis
Valley Fever|Coccidioidomycosis
Varicose Veins
Vascular Diseases
Vasculitis|Angiitis
Viral Infections
Vision Impairment and Blindness|Low vision
Vitiligo
Voice Disorders|Vocal disorders
Von Hippel-Lindau Syndrome|VHL
Vulvar Cancer
Vulvar Disorders
Walking Problems
Warts|Verruca
West Nile Virus|WNV
Whooping Cough|Pertussis
Wilms Tumor|Nephroblastoma
Wilson Disease|Copper storage disease|Hepatolenticular degeneration
Wounds and Injuries|Traumatic injuries
Wrist Injuries and Disorders
Yeast Infections|Candidiasis|Moniliasis
Zika Virus|Zika
''';
