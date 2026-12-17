# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Dicionário na interface", type: :request do
  describe "ler" do
    before { sign_in_as }

    it "lista as entidades com o que cada uma tem" do
      create(:test_type, name: "Hemoglobina")
      create(:test_type, :draft, name: "Por publicar")

      get dictionary_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Testes")
    end

    it "procura pelo nome e pelo código" do
      wanted = create(:test_type, name: "Hemoglobina")
      other = create(:test_type, name: "Glicemia")

      get dictionary_entity_path("test_types"), params: { q: "Hemo" }
      expect(response.body).to include("Hemoglobina")
      expect(response.body).not_to include("Glicemia")

      get dictionary_entity_path("test_types"), params: { q: wanted.national_code }
      expect(response.body).to include(wanted.national_code)
      expect(response.body).not_to include(other.national_code)
    end

    describe "por um código de outro sistema" do
      def reasons_of(name)
        row = Nokogiri::HTML(response.body).css("tbody tr").find { |tr| tr.text.include?(name) }
        row&.css("[data-match-reasons] span")&.map { |badge| badge.text.strip }
      end

      it "encontra o teste pelo código rápido e diz que foi por ele" do
        create(:test_type, name: "Hepatite A", apolo_code: "70")
        create(:test_type, name: "Glicemia")

        get dictionary_entity_path("test_types"), params: { q: "70" }

        expect(response.body).to include("Hepatite A")
        expect(response.body).not_to include("Glicemia")
        expect(reasons_of("Hepatite A")).to eq([ "Código rápido 70" ])
      end

      # O mesmo número pode ser o código Apolo de um teste e o id mLab de outro.
      # Aparecem os dois, cada um com a origem do número.
      it "mostra todos os testes que o número nomeia, cada um com a sua origem" do
        create(:test_type, name: "Hepatite A", apolo_code: "111")
        by_mlab = create(:test_type, name: "Carga viral")
        create(:external_mapping, system: "mlab", entity_type: "test_types", external_code: "111",
                                  entity_uuid: by_mlab.uuid)

        get dictionary_entity_path("test_types"), params: { q: "111" }

        expect(reasons_of("Hepatite A")).to eq([ "Código rápido 111" ])
        expect(reasons_of("Carga viral")).to eq([ "id mLab 111" ])
      end

      it "diz quando foi pelo código nacional" do
        wanted = create(:test_type, name: "Hemoglobina")

        get dictionary_entity_path("test_types"), params: { q: wanted.national_code.downcase }

        expect(reasons_of("Hemoglobina")).to eq([ wanted.national_code ])
      end

      it "não procura por um código que só um cliente conhece" do
        client = create(:api_client)
        create(:external_mapping, system: "emr", entity_type: "test_types", external_code: "999",
                                  entity_uuid: create(:test_type, name: "Privado").uuid, api_client: client)

        get dictionary_entity_path("test_types"), params: { q: "999" }

        expect(response.body).not_to include("Privado")
      end
    end

    it "mostra o código rápido de cada teste na lista" do
      create(:test_type, name: "Hepatite A", apolo_code: "70")
      create(:test_type, name: "Glicemia")

      get dictionary_entity_path("test_types")

      expect(response.body).to include("Código rápido")
      expect(response.body).to include(">70</span>")
      expect(response.body).to include("sem código")
    end

    it "diz que cobertura LOINC existe, que é a razão de este ecrã existir" do
      create(:test_type, loinc_code: "718-7")
      create(:test_type, loinc_code: nil)

      get dictionary_entity_path("test_types")

      expect(response.body).to include("Cobertura LOINC")
      expect(response.body).to include("50%")
      expect(response.body).to include("sem LOINC")
    end

    it "não mede cobertura onde um código LOINC nunca significaria nada" do
      create(:department)

      get dictionary_entity_path("departments")

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Cobertura LOINC")
    end

    it "mostra a cobertura de todo o dicionário logo à entrada" do
      create(:test_type, loinc_code: "718-7")
      create(:test_type, loinc_code: nil)
      create(:department, loinc_code: nil)

      get dictionary_path

      expect(response.body).to include("Cobertura LOINC")
      expect(response.body).to include("1 de 2 entradas curáveis")
    end

    # O registo de laboratórios anda no dicionário, e por isso ganha o ecrã de
    # graça: é o que o nó nacional mantém e o que os nós locais consultam para
    # saber para onde podem referir uma amostra.
    it "lista o registo de laboratórios como mais uma entidade" do
      create(:facility, national_code: "HCM", name: "Hospital Central de Maputo")
      create(:lab, name: "Laboratório Central de Maputo", facility_code: "HCM")

      get dictionary_path

      expect(response.body).to include("Laboratórios")

      get dictionary_entity_path("labs")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Laboratório Central de Maputo")
    end

    it "não conhece uma entidade que não existe" do
      get dictionary_entity_path("bananas")

      expect(response).to redirect_to(root_path)
    end
  end

  describe "escrever", mode: :national do
    it "não é para um operador comum" do
      sign_in_as
      entry = create(:test_type, :draft)

      get edit_dictionary_entry_path("test_types", entry.national_code)

      expect(response).to redirect_to(root_path)
    end

    describe "sendo administrador" do
      before { sign_in_as :admin }

      it "cria uma entrada como rascunho, com código nacional atribuído" do
        post dictionary_entries_path("test_types"), params: { entry: { name: "Carga viral" } }

        entry = TestType.find_by(name: "Carga viral")
        expect(entry).to be_draft
        expect(entry.national_code).to match(/\AMOZ-TT-\d{4}\z/)
      end

      it "cura um código LOINC e faz a entrada avançar de revisão" do
        entry = create(:test_type, name: "Hemoglobina", loinc_code: nil)
        before_revision = entry.revision

        patch dictionary_entry_path("test_types", entry.national_code),
              params: { entry: { name: "Hemoglobina", loinc_code: "718-7" } }

        expect(entry.reload.loinc_code).to eq("718-7")
        expect(entry.revision).to be > before_revision
      end

      it "dá um código Apolo a um teste que já existe, e republica-o" do
        entry = create(:test_type, name: "Hepatite A")
        before_revision = entry.revision

        patch dictionary_entry_path("test_types", entry.national_code),
              params: { entry: { name: "Hepatite A", apolo_code: "70" } }

        expect(response).to redirect_to(dictionary_entity_path("test_types"))
        expect(entry.reload.apolo_code).to eq("70")
        expect(entry.revision).to be > before_revision
      end

      it "mostra o código rápido no ecrã do teste" do
        entry = create(:test_type, apolo_code: "70")

        get edit_dictionary_entry_path("test_types", entry.national_code)

        expect(response.body).to include("Código rápido")
        expect(response.body).to include('name="entry[apolo_code]"')
        expect(response.body).to include("Código rápido 70")
      end

      it "recusa um código rápido que já é de outro teste" do
        holder = create(:test_type, name: "Hepatite A", apolo_code: "70")
        entry = create(:test_type, name: "Glicemia")

        patch dictionary_entry_path("test_types", entry.national_code),
              params: { entry: { name: "Glicemia", apolo_code: "70" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("já é o código rápido de #{holder.national_code}")
        expect(entry.reload.apolo_code).to be_nil
      end

      it "cria um teste já com o código Apolo" do
        post dictionary_entries_path("test_types"), params: { entry: { name: "Hepatite A", apolo_code: "70" } }

        expect(TestType.find_by(name: "Hepatite A").apolo_code).to eq("70")
      end

      it "dá um código rápido a um painel e mostra-o na lista" do
        entry = create(:test_panel, name: "Perfil Renal")

        patch dictionary_entry_path("test_panels", entry.national_code),
              params: { entry: { name: "Perfil Renal", apolo_code: "9002" } }
        expect(entry.reload.apolo_code).to eq("9002")

        get dictionary_entity_path("test_panels")

        expect(response.body).to include("Código rápido")
        expect(response.body).to include("9002")
      end

      it "activa um rascunho e assina quem o fez" do
        user = create(:user, :admin, name: "Ana Machava", email: "ana@hcm.gov.mz")
        sign_in(user)
        entry = create(:test_type, :draft)

        post activate_dictionary_entry_path("test_types", entry.national_code)

        expect(entry.reload).to be_active
        expect(DictionaryStatusChange.where(entity_uuid: entry.uuid).last.actor).to eq("Ana Machava <ana@hcm.gov.mz>")
      end

      it "avisa, no ecrã e ao activar, que as associações em rascunho ficam de fora" do
        entry = create(:test_type, :draft)
        entry.indicators << create(:indicator, :draft, name: "Glóbulos vermelhos")
        entry.indicators << create(:indicator, name: "Hemoglobina")

        get edit_dictionary_entry_path("test_types", entry.national_code)

        expect(response.body).to include("Associações ainda em rascunho: Glóbulos vermelhos.")
        expect(response.body).not_to include("rascunho: Glóbulos vermelhos, Hemoglobina")

        post activate_dictionary_entry_path("test_types", entry.national_code)

        expect(entry.reload).to be_active
        expect(entry.indicators.find_by(name: "Glóbulos vermelhos")).to be_draft
        expect(flash[:alert]).to include("fora da publicação: Glóbulos vermelhos.")
      end

      it "activa sem aviso quando tudo o que está associado já foi publicado" do
        entry = create(:test_type, :draft)
        entry.indicators << create(:indicator)

        post activate_dictionary_entry_path("test_types", entry.national_code)

        expect(flash[:alert]).to be_nil
      end

      it "retira uma entrada em vez de a apagar, para os nós locais saberem que saiu" do
        entry = create(:test_type)

        post retire_dictionary_entry_path("test_types", entry.national_code)

        expect(entry.reload).to be_retired
        expect(TestType.count).to eq(1)
      end

      it "promove os rascunhos em bloco e retém os inutilizáveis" do
        usable = create(:test_type, :draft)
        usable.indicators << create(:indicator)
        usable.specimen_types << create(:specimen_type)
        unusable = create(:test_type, :draft)

        post promote_dictionary_path

        expect(usable.reload).to be_active
        expect(unusable.reload).to be_draft
      end
    end
  end

  describe "num nó local", mode: :local do
    it "não tem sequer rota para editar o dicionário" do
      expect(Rails.application.routes.url_helpers).not_to respond_to(:edit_dictionary_entry_path)
    end
  end
end
